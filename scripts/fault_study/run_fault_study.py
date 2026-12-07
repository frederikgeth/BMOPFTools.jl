#!/usr/bin/env python3
"""Run the fault-detection study: inject each seeded fault, run the evidence
classes, and record which classes detect it.

    python3 scripts/fault_study/run_fault_study.py --workdir DIR [--faults id,...]

The engine source is never modified in this checkout. A detached git worktree
of HEAD is created under DIR, a copy of the test environment is pointed at it,
and each fault is applied there and reverted after its run. Results are
written to scripts/fault_study/results.json (override with --out).
"""
import argparse, json, os, re, shutil, subprocess, sys, time, tomllib
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]


def sh(*args, **kw):
    return subprocess.run(args, check=True, text=True, capture_output=True, **kw)


def setup(workdir: Path):
    wt = workdir / "worktree"
    if not wt.exists():
        sh("git", "-C", str(ROOT), "worktree", "add", "--detach", str(wt), "HEAD")
    env = workdir / "env"
    env.mkdir(parents=True, exist_ok=True)
    shutil.copy(ROOT / "test" / "Project.toml", env / "Project.toml")
    manifest = (ROOT / "test" / "Manifest.toml").read_text()
    # Point the package entry at the worktree. Match within the BMOPFTools
    # block only, up to its first `path` line.
    manifest, n = re.subn(r'(\[\[deps\.BMOPFTools\]\]\n(?:[^\n]*\n)*?)path = "[^"]*"',
                          lambda m: m.group(1) + f'path = "{wt}"', manifest, count=1)
    if n != 1:
        raise RuntimeError("could not point the test environment at the worktree")
    (env / "Manifest.toml").write_text(manifest)
    # Guard: the environment must load the package from the worktree, or every
    # fault would be applied to code that is never run.
    loaded = subprocess.run(["julia", f"--project={env}", "--startup-file=no", "-e",
                             "using BMOPFTools; print(pathof(BMOPFTools))"],
                            text=True, capture_output=True, check=True).stdout.strip()
    if not loaded.startswith(str(wt)):
        raise RuntimeError(f"the test environment loads {loaded}, not the worktree {wt}")
    return wt, env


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


FAILURE = re.compile(r"^(?:.*?: )?(Test Failed|Error During Test) at (\S+?):\d+", re.M)
FRAME = re.compile(r"@ \S*?/(\w+_tests\.jl):\d+")


def attribute(output: str):
    """Test file => number of failing or erroring assertions it called."""
    counts = {}
    starts = [m for m in FAILURE.finditer(output)]
    for i, m in enumerate(starts):
        block = output[m.start(): starts[i + 1].start() if i + 1 < len(starts) else len(output)]
        location = os.path.basename(m.group(2))
        frames = FRAME.findall(block)
        test_file = location if location.endswith("_tests.jl") else (frames[0] if frames else location)
        counts[test_file] = counts.get(test_file, 0) + 1
    return counts


def run(wt: Path, env: Path, patterns, timeout):
    cmd = ["julia", f"--project={env}", "--startup-file=no",
           str(wt / "test" / "run_selected.jl"), *patterns]
    start = time.time()
    try:
        proc = subprocess.run(cmd, text=True, capture_output=True, timeout=timeout,
                              env={**os.environ, "BMOPF_REQUIRE_TEST_DEPS": "true"})
        output, code = proc.stdout + proc.stderr, proc.returncode
    except subprocess.TimeoutExpired as e:
        output, code = (e.stdout or "") + (e.stderr or "") if isinstance(e.stdout, str) else "", -1
    return output, code, time.time() - start


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--workdir", required=True, type=Path)
    ap.add_argument("--out", type=Path, default=None,
                    help="results file (default: <workdir>/results.json; copy it into the repository to publish)")
    ap.add_argument("--faults", default="")
    ap.add_argument("--timeout", type=int, default=3600)
    args = ap.parse_args()

    spec = tomllib.loads((ROOT / "scripts" / "fault_study" / "faults.toml").read_text())
    classes = spec["classes"]
    file_class = {f: c for c, files in classes.items() for f in files}
    patterns = [f.removesuffix(".jl") for files in classes.values() for f in files]
    wanted = [f for f in args.faults.split(",") if f]
    faults = [f for f in spec["fault"] if not wanted or f["id"] in wanted]

    args.out = args.out or args.workdir / "results.json"
    wt, env = setup(args.workdir)
    revert(wt)
    log_dir = args.workdir / "logs"
    log_dir.mkdir(exist_ok=True)
    results = json.loads(args.out.read_text()) if args.out.exists() else {}
    commit = sh("git", "-C", str(wt), "rev-parse", "HEAD").stdout.strip()

    for fault in [{"id": "baseline", "edits": []}] + faults:
        print(f"== {fault['id']}", flush=True)
        try:
            apply(wt, fault)
            output, code, seconds = run(wt, env, patterns, args.timeout)
        finally:
            revert(wt)
        (log_dir / f"{fault['id']}.log").write_text(output)
        files = attribute(output)
        summary = re.findall(r"^BMOPFTools\s*\|.*$", output, re.M)
        detected = {}
        for test_file, n in files.items():
            cls = file_class.get(test_file, "other")
            detected[cls] = detected.get(cls, 0) + n
        aborted = code != 0 and not files
        # Guard: the run must have exercised the worktree's source.
        if str(wt) not in output:
            sys.exit(f"{fault['id']}: the run did not load the worktree; results would be meaningless")
        results[fault["id"]] = {
            "detected_by": detected, "files": files, "exit_code": code,
            "aborted": aborted, "summary": summary[-1].strip() if summary else "",
            "seconds": round(seconds), "commit": commit,
        }
        print(json.dumps(results[fault["id"]]), flush=True)
        args.out.write_text(json.dumps(results, indent=2, sort_keys=True) + "\n")
        if fault["id"] == "baseline" and (files or code != 0):
            sys.exit("baseline does not pass; fix the environment before running faults")


if __name__ == "__main__":
    main()
