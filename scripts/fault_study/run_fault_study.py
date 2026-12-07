#!/usr/bin/env python3
"""Run the fault-detection study: inject each seeded fault, run every test
group in its own process, and record what each group reports.

    python3 scripts/fault_study/run_fault_study.py --workdir DIR [--faults id,...] [--fresh]

The engine source is never modified in this checkout. A detached git worktree
of HEAD is created under DIR (an existing one must be clean and at HEAD), a
copy of the test environment is pointed at it, and each fault is applied
there and reverted after its runs. Results go to DIR/results.json; copy that
file into scripts/fault_study/ to publish it.

A run is trusted only if every group process reports, from inside Julia, that
it loaded the package and its OPF extension from the worktree, and ends with a
completion marker. Results carry the commit, the hashes of the study's inputs
and the backend versions; a results file with different ones is refused unless
--fresh is given, so runs from different revisions are never mixed.
"""
import argparse, hashlib, json, os, re, shutil, subprocess, sys, time, tomllib
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
HERE = ROOT / "scripts" / "fault_study"


def sh(*args, **kw):
    return subprocess.run(args, check=True, text=True, capture_output=True, **kw)


def sha256(path: Path) -> str:
    return hashlib.sha256(path.read_bytes()).hexdigest()


def setup_worktree(workdir: Path) -> Path:
    wt = workdir / "worktree"
    head = sh("git", "-C", str(ROOT), "rev-parse", "HEAD").stdout.strip()
    if wt.exists():
        registered = sh("git", "-C", str(ROOT), "worktree", "list", "--porcelain").stdout
        if f"worktree {wt.resolve()}" not in registered:
            sys.exit(f"{wt} exists but is not a worktree of {ROOT}; remove it first")
        if sh("git", "-C", str(wt), "rev-parse", "HEAD").stdout.strip() != head:
            sys.exit(f"{wt} is not at HEAD ({head[:9]}); remove it first")
        if sh("git", "-C", str(wt), "status", "--porcelain", "--untracked-files=no").stdout.strip():
            sys.exit(f"{wt} has modified tracked files; inspect and remove it first")
    else:
        sh("git", "-C", str(ROOT), "worktree", "add", "--detach", str(wt), "HEAD")
    return wt


def setup_env(workdir: Path, wt: Path) -> Path:
    env = workdir / "env"
    env.mkdir(parents=True, exist_ok=True)
    shutil.copy(ROOT / "test" / "Project.toml", env / "Project.toml")
    manifest = (ROOT / "test" / "Manifest.toml").read_text()
    # Point the package entry at the worktree: within the BMOPFTools block only,
    # up to its first `path` line (its `deps = [...]` line contains a bracket).
    manifest, n = re.subn(r'(\[\[deps\.BMOPFTools\]\]\n(?:[^\n]*\n)*?)path = "[^"]*"',
                          lambda m: m.group(1) + f'path = "{wt}"', manifest, count=1)
    if n != 1:
        sys.exit("could not point the test environment at the worktree")
    (env / "Manifest.toml").write_text(manifest)
    return env


def backend_versions(env: Path) -> dict:
    code = ('import Pkg, OpenDSSDirect; '
            'for (_, d) in Pkg.dependencies(); '
            'd.name in ("Ipopt", "Ipopt_jll", "JuMP", "OpenDSSDirect") && println(d.name, "=", d.version); end; '
            'println("julia=", VERSION); println("dss=", split(OpenDSSDirect.Basic.Version(), " based")[1])')
    out = sh("julia", f"--project={env}", "--startup-file=no", "-e", code).stdout
    return dict(line.split("=", 1) for line in out.strip().splitlines() if "=" in line)


def apply(wt: Path, fault):
    for edit in fault["edits"]:
        path = wt / edit["file"]
        text = path.read_text()
        count = text.count(edit["old"])
        if count != edit.get("count", 1):
            raise RuntimeError(f"{fault['id']}: {edit['file']} has {count} matches")
        path.write_text(text.replace(edit["old"], edit["new"]))


def revert(wt: Path):
    sh("git", "-C", str(wt), "checkout", "--", ".")


FAILURE = re.compile(r"^(?P<testset>.*?): (?P<kind>Test Failed|Error During Test) at (?P<file>\S+?):(?P<line>\d+)", re.M)
FRAME = re.compile(r"@ \S*?/(\w+_tests\.jl):(\d+)")
SUMMARY_HEADER = re.compile(r"^Test Summary:\s*\|(.*)$", re.M)


def parse_failures(output: str):
    """Each failing or erroring assertion, with its test file, kind and text."""
    records = []
    starts = list(FAILURE.finditer(output))
    for i, m in enumerate(starts):
        block = output[m.start(): starts[i + 1].start() if i + 1 < len(starts) else len(output)]
        location = os.path.basename(m.group("file"))
        frames = FRAME.findall(block)
        test_file, line = (location, m.group("line")) if location.endswith("_tests.jl") else \
                          (frames[0] if frames else (location, m.group("line")))
        expression = re.search(r"Expression: (.*)", block)
        evaluated = re.search(r"Evaluated: (.*)", block)
        exception = re.search(r"\n\s+(\w+(?:Error|Exception)\b.*)", block)
        if m.group("kind") == "Error During Test":
            kind = "error"
        elif expression and "termination_status" in expression.group(1):
            kind = "solve_status"
        else:
            kind = "assertion"
        records.append({
            "testset": m.group("testset").strip()[-120:], "file": test_file, "line": int(line), "kind": kind,
            "expression": (expression.group(1).strip()[:200] if expression else None),
            "evaluated": (evaluated.group(1).strip()[:200] if evaluated else None),
            "exception": (exception.group(1).strip()[:200] if exception and kind == "error" else None),
        })
    return records


def parse_counts(output: str):
    """Pass/Fail/Error/Broken of the outermost summary (the last one printed)."""
    headers = list(SUMMARY_HEADER.finditer(output))
    if not headers:
        return None
    header = headers[-1]
    columns = [c.strip() for c in header.group(1).split() if c.strip()]
    line = output[header.end():].lstrip("\n").splitlines()[0]
    values = [int(v) for v in re.findall(r"\b\d+\b", line.split("|", 1)[1])] if "|" in line else []
    counts = {}
    for name, value in zip(columns, values):
        if name in ("Pass", "Fail", "Error", "Broken", "Total"):
            counts[name.lower()] = value
    return counts


def run_group(wt: Path, env: Path, files, timeout):
    cmd = ["julia", f"--project={env}", "--startup-file=no", str(HERE / "run_group.jl"), str(wt), *files]
    start = time.time()
    try:
        proc = subprocess.run(cmd, text=True, capture_output=True, timeout=timeout,
                              env={**os.environ, "BMOPF_REQUIRE_TEST_DEPS": "true"})
        output = proc.stdout + proc.stderr
    except subprocess.TimeoutExpired as e:
        output = (e.stdout or "") + (e.stderr or "") if isinstance(e.stdout, str) else ""
    seconds = round(time.time() - start)
    marks = dict(re.findall(r"^FAULTSTUDY\|(package|extension|end)\|(.*)$", output, re.M))
    loaded = (marks.get("package", "").startswith(str(wt / "src")) and
              marks.get("extension", "").startswith(str(wt / "ext")))
    failures = parse_failures(output)
    counts = parse_counts(output)
    if not loaded:
        outcome = "wrong_source"
    elif marks.get("end") != "completed" or counts is None:
        outcome = "incomplete"
    elif failures:
        outcome = "detected"
    else:
        outcome = "passed"
    kinds = {}
    for f in failures:
        kinds[f["kind"]] = kinds.get(f["kind"], 0) + 1
    return {"outcome": outcome, "kinds": kinds, "counts": counts, "failures": failures,
            "end": marks.get("end"), "seconds": seconds}, output


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--workdir", required=True, type=Path)
    ap.add_argument("--faults", default="")
    ap.add_argument("--fresh", action="store_true", help="discard an existing results file with different metadata")
    ap.add_argument("--timeout", type=int, default=3600)
    args = ap.parse_args()

    spec = tomllib.loads((HERE / "faults.toml").read_text())
    groups = spec["groups"]
    wanted = [f for f in args.faults.split(",") if f]
    faults = [f for f in spec["fault"] if not wanted or f["id"] in wanted]

    wt = setup_worktree(args.workdir)
    revert(wt)
    env = setup_env(args.workdir, wt)
    meta = {
        "commit": sh("git", "-C", str(wt), "rev-parse", "HEAD").stdout.strip(),
        "inputs": {name: sha256(HERE / name) for name in ("faults.toml", "run_group.jl", "run_fault_study.py")},
        "backend": backend_versions(env),
        "groups": {g: groups[g]["files"] for g in groups},
    }
    out_path = args.workdir / "results.json"
    results = {"meta": meta, "runs": {}}
    if out_path.exists():
        existing = json.loads(out_path.read_text())
        if existing.get("meta") == meta:
            results = existing
        elif not args.fresh:
            sys.exit(f"{out_path} was produced with different metadata; use --fresh to discard it")
    log_dir = args.workdir / "logs"
    log_dir.mkdir(exist_ok=True)

    for fault in [{"id": "baseline", "edits": []}] + faults:
        print(f"== {fault['id']}", flush=True)
        record = {}
        try:
            apply(wt, fault)
            for g in groups:
                record[g], output = run_group(wt, env, groups[g]["files"], args.timeout)
                (log_dir / f"{fault['id']}__{g}.log").write_text(output)
                print(f"   {g}: {record[g]['outcome']} {record[g]['kinds']} ({record[g]['seconds']} s)", flush=True)
        finally:
            revert(wt)
        outcomes = {r["outcome"] for r in record.values()}
        if outcomes & {"wrong_source"}:
            sys.exit(f"{fault['id']}: a group did not load the worktree's source")
        if fault["id"] == "baseline":
            if outcomes != {"passed"}:
                sys.exit("the baseline does not pass in every group; fix that first")
        else:
            base = results["runs"]["baseline"]
            for g, r in record.items():
                total, base_total = (r["counts"] or {}).get("total"), base[g]["counts"].get("total")
                r["assertions_vs_baseline"] = None if total is None else total - base_total
        verdict = ("detected" if "detected" in outcomes else
                   "incomplete" if "incomplete" in outcomes else "survived")
        results["runs"][fault["id"]] = {"verdict": verdict, **record} if fault["id"] != "baseline" else record
        out_path.write_text(json.dumps(results, indent=2, sort_keys=True) + "\n")


if __name__ == "__main__":
    main()
