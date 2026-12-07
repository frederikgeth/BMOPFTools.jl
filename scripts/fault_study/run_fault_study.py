#!/usr/bin/env python3
"""Run the fault-detection study: inject each seeded fault, run every test
group in its own process, and record what each group reports.

    python3 scripts/fault_study/run_fault_study.py --workdir DIR [--commit REV] [--faults id,...] [--fresh]

The engine source is never modified in this checkout. A detached git worktree
of REV (default HEAD) is created under DIR (an existing one must be clean and
at REV), a copy of the test environment is pointed at it, and each fault is
applied there and reverted after its runs. The harness itself (this script,
run_group.jl and faults.toml) is always the one in this checkout. Results go
to DIR/results.json; copy that file into scripts/fault_study/ to publish it.

A group run counts only if its process reports, from inside Julia, that it
loaded the package and its OPF extension from the worktree, that every
requested test file exists, and the totals of its outer test set; the totals
must match the failures printed, and the assertion count must match the
baseline's unless an error explains the difference. Results carry the
studied commit, the hashes of the study's inputs, and every package version
of the resolved test environment with the environment's hash; a results file
with different ones is refused unless --fresh is given, so runs are never
mixed.
"""
import argparse, hashlib, json, os, re, shutil, subprocess, sys, time, tomllib
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
HERE = ROOT / "scripts" / "fault_study"


def sh(*args, **kw):
    return subprocess.run(args, check=True, text=True, capture_output=True, **kw)


def sha256(path: Path) -> str:
    return hashlib.sha256(path.read_bytes()).hexdigest()


def setup_worktree(workdir: Path, rev: str) -> Path:
    wt = workdir / "worktree"
    head = sh("git", "-C", str(ROOT), "rev-parse", rev + "^{commit}").stdout.strip()
    if wt.exists():
        registered = sh("git", "-C", str(ROOT), "worktree", "list", "--porcelain").stdout
        if f"worktree {wt.resolve()}" not in registered:
            sys.exit(f"{wt} exists but is not a worktree of {ROOT}; remove it first")
        if sh("git", "-C", str(wt), "rev-parse", "HEAD").stdout.strip() != head:
            sys.exit(f"{wt} is not at {rev} ({head[:9]}); remove it first")
        if sh("git", "-C", str(wt), "status", "--porcelain", "--untracked-files=no").stdout.strip():
            sys.exit(f"{wt} has modified tracked files; inspect and remove it first")
    else:
        sh("git", "-C", str(ROOT), "worktree", "add", "--detach", str(wt), head)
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


def environment_record(env: Path, wt: Path) -> dict:
    """Every package version of the resolved test environment, and the
    SHA-256 of its Manifest with the worktree path replaced by a placeholder,
    so two runs of the same environment hash alike wherever they ran."""
    manifest = (env / "Manifest.toml").read_text()
    normalized = manifest.replace(str(wt), "<worktree>")
    versions = {}
    for block in re.split(r"\n(?=\[\[deps\.)", manifest):
        name = re.match(r"\[\[deps\.([^\]]+)\]\]", block)
        version = re.search(r'^version = "([^"]+)"', block, re.M)
        if name:
            versions[name.group(1)] = version.group(1) if version else "path"
    return {"manifest_sha256": hashlib.sha256(normalized.encode()).hexdigest(),
            "packages": dict(sorted(versions.items()))}


def backend_versions(env: Path) -> dict:
    code = ('import Pkg, OpenDSSDirect; '
            'for (_, d) in Pkg.dependencies(); '
            'd.name in ("Ipopt", "Ipopt_jll", "JuMP", "OpenDSSDirect") && println(d.name, "=", d.version); end; '
            'println("julia=", VERSION); println("dss=", split(OpenDSSDirect.Basic.Version(), " based")[1])')
    out = sh("julia", f"--project={env}", "--startup-file=no", "-e", code).stdout
    return dict(line.split("=", 1) for line in out.strip().splitlines() if "=" in line)


def present_files(wt: Path, groups) -> dict:
    """For each group, the files the worktree's runtests.jl includes. A file
    the group lists that does not exist at the studied revision (a test added
    later) is recorded as absent and not requested."""
    included = set(re.findall(r'include\("([^"]+_tests\.jl)"\)', (wt / "test" / "runtests.jl").read_text()))
    return {g: [f for f in groups[g]["files"] if f in included] for g in groups}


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


# A solve-status check: its expression names the termination status, or its
# evaluated form compares MathOptInterface status strings (a local variable
# holding the status, as in `status in REJECTED_STATUSES`).
STATUS = re.compile(r'"(LOCALLY_SOLVED|ALMOST_LOCALLY_SOLVED|OPTIMAL|LOCALLY_INFEASIBLE|INFEASIBLE|'
                    r'ITERATION_LIMIT|TIME_LIMIT|NUMERICAL_ERROR|SLOW_PROGRESS|NORM_LIMIT|'
                    r'INVALID_MODEL|OTHER_ERROR|INFEASIBLE_OR_UNBOUNDED|DUAL_INFEASIBLE)"')
FAILURE = re.compile(r"^(?P<testset>.*?): (?P<kind>Test Failed|Error During Test) at (?P<file>\S+?):(?P<line>\d+)", re.M)
FRAME = re.compile(r"@ \S*?/(\w+_tests\.jl):(\d+)")


def parse_failures(output: str):
    """Each failing or erroring assertion, with its test file, kind and text."""
    records = []
    failed_solve = set()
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
        testset = m.group("testset").strip()
        text = (expression.group(1) if expression else "") + " " + (evaluated.group(1) if evaluated else "")
        if m.group("kind") == "Error During Test":
            kind = "error"
        elif "termination_status" in text or STATUS.search(text):
            kind = "solve_status"
            failed_solve.add(testset)
        elif testset in failed_solve:
            # A numerical comparison in a test set whose solve already
            # failed may read values of a rejected point; it is not credited
            # as electrical evidence.
            kind = "after_failed_solve"
        else:
            kind = "assertion"
        records.append({
            "testset": testset[-120:], "file": test_file, "line": int(line), "kind": kind,
            "expression": (expression.group(1).strip()[:200] if expression else None),
            "evaluated": (evaluated.group(1).strip()[:200] if evaluated else None),
            "exception": (exception.group(1).strip()[:200] if exception and kind == "error" else None),
        })
    return records


def parse_counts(output: str):
    """Pass/Fail/Error/Broken of the run's outer test set, as run_group.jl
    reads them from Julia, or None when the marker is missing."""
    m = re.search(r"^FAULTSTUDY\|counts\|(\d+)\|(\d+)\|(\d+)\|(\d+)$", output, re.M)
    if not m:
        return None
    p, f, e, b = map(int, m.groups())
    return {"pass": p, "fail": f, "error": e, "broken": b, "total": p + f + e + b}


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
    return {**classify(output, wt), "seconds": seconds}, output


def classify(output: str, wt: Path) -> dict:
    """The outcome of one group run from its output: whether it loaded the
    worktree, selected every file, finished, and reconciled its totals."""
    marks = dict(re.findall(r"^FAULTSTUDY\|(package|extension|end)\|(.*)$", output, re.M))
    unmatched = re.findall(r"^FAULTSTUDY\|unmatched\|(.*)$", output, re.M)
    loaded = (marks.get("package", "").startswith(str(wt / "src")) and
              marks.get("extension", "").startswith(str(wt / "ext")))
    failures = parse_failures(output)
    counts = parse_counts(output)
    kinds = {}
    for f in failures:
        kinds[f["kind"]] = kinds.get(f["kind"], 0) + 1
    # The printed failures must account for the totals Julia recorded.
    printed_errors = kinds.get("error", 0)
    printed_fails = len(failures) - printed_errors
    reconciled = counts is not None and counts["fail"] == printed_fails and counts["error"] == printed_errors
    if not loaded:
        outcome = "wrong_source"
    elif unmatched:
        outcome = "selection_failed"
    elif marks.get("end") != "finished" or counts is None:
        outcome = "incomplete"
    elif not reconciled:
        outcome = "unreconciled"
    elif failures:
        outcome = "detected"
    else:
        outcome = "passed"
    return {"outcome": outcome, "kinds": kinds, "counts": counts, "failures": failures,
            "unmatched": unmatched, "end": marks.get("end")}


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--workdir", required=True, type=Path)
    ap.add_argument("--commit", default="HEAD", help="the revision to study (default HEAD)")
    ap.add_argument("--faults", default="")
    ap.add_argument("--fresh", action="store_true", help="discard an existing results file with different metadata")
    ap.add_argument("--timeout", type=int, default=3600)
    args = ap.parse_args()

    spec = tomllib.loads((HERE / "faults.toml").read_text())
    groups = spec["groups"]
    wanted = [f for f in args.faults.split(",") if f]
    faults = [f for f in spec["fault"] if not wanted or f["id"] in wanted]

    wt = setup_worktree(args.workdir, args.commit)
    revert(wt)
    env = setup_env(args.workdir, wt)
    meta = {
        "commit": sh("git", "-C", str(wt), "rev-parse", "HEAD").stdout.strip(),
        "inputs": {name: sha256(HERE / name) for name in ("faults.toml", "run_group.jl", "run_fault_study.py")},
        "backend": backend_versions(env),
        "environment": environment_record(env, wt),
        "groups": {g: groups[g]["files"] for g in groups},
    }
    present = present_files(wt, groups)
    meta["absent_files"] = {g: [f for f in groups[g]["files"] if f not in present[g]] for g in groups}
    if any(not files for files in present.values()):
        sys.exit("a group has none of its test files at this revision")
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
                record[g], output = run_group(wt, env, present[g], args.timeout)
                (log_dir / f"{fault['id']}__{g}.log").write_text(output)
                print(f"   {g}: {record[g]['outcome']} {record[g]['kinds']} ({record[g]['seconds']} s)", flush=True)
        finally:
            revert(wt)
        outcomes = {r["outcome"] for r in record.values()}
        if outcomes & {"wrong_source", "selection_failed"}:
            sys.exit(f"{fault['id']}: a group did not load the worktree's source or a test file is missing")
        if fault["id"] == "baseline":
            if outcomes != {"passed"}:
                sys.exit("the baseline does not pass in every group; fix that first")
        else:
            base = results["runs"]["baseline"]
            for g, r in record.items():
                total, base_total = (r["counts"] or {}).get("total"), base[g]["counts"].get("total")
                delta = None if total is None else total - base_total
                r["assertions_vs_baseline"] = delta
                # Fewer tests than the baseline: some never ran. With an error
                # recorded that is explained (a test set threw); without one,
                # a pass is not a survival.
                r["coverage_loss"] = delta is not None and delta < 0
                if r["outcome"] == "passed" and delta not in (None, 0):
                    r["outcome"] = "incomplete"
            outcomes = {r["outcome"] for r in record.values()}
        verdict = ("detected" if "detected" in outcomes else
                   "survived" if outcomes == {"passed"} else "incomplete")
        results["runs"][fault["id"]] = {"verdict": verdict, **record} if fault["id"] != "baseline" else record
        out_path.write_text(json.dumps(results, indent=2, sort_keys=True) + "\n")


if __name__ == "__main__":
    main()
