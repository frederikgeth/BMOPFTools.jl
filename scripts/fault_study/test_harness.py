#!/usr/bin/env python3
"""Self-test of the fault-study harness.

    python3 scripts/fault_study/test_harness.py           # classifier only
    python3 scripts/fault_study/test_harness.py --julia   # also run_group.jl end to end

The classifier tests feed synthetic group output to `classify`. The Julia test
runs run_group.jl on a throwaway worktree whose single test file throws before
two of its assertions, and checks the totals it reports. It needs the test
environment (`julia --project=test`).
"""
import shutil, subprocess, sys, tempfile
from pathlib import Path

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[1]
sys.path.insert(0, str(HERE))
from run_fault_study import classify  # noqa: E402

WT = Path("/wt")
LOADED = f"FAULTSTUDY|package|{WT}/src/BMOPFTools.jl\nFAULTSTUDY|extension|{WT}/ext/BMOPFOpfExt/BMOPFOpfExt.jl\n"


def run(counts, body="", end="finished"):
    text = LOADED + body
    if counts is not None:
        text += "FAULTSTUDY|counts|" + "|".join(map(str, counts)) + "\n"
    return classify(text + f"FAULTSTUDY|end|{end}\n", WT)


def failure(testset, expression, evaluated, kind="Test Failed"):
    return (f"{testset}: {kind} at {WT}/test/demo_tests.jl:10\n"
            f"  Expression: {expression}\n   Evaluated: {evaluated}\n")


def check(name, got, want):
    ok = got == want
    print(("ok   " if ok else "FAIL ") + name + ("" if ok else f": got {got!r}, want {want!r}"))
    return ok


def classifier_tests():
    results = []
    # A failure count with no printed detail is not a pass.
    results.append(check("unexplained failure count", run((5, 1, 0, 0))["outcome"], "unreconciled"))
    # A printed failure without the totals marker did not finish.
    results.append(check("missing totals", run(None, failure("T", "a == b", "1 == 2"))["outcome"], "incomplete"))
    results.append(check("clean pass", run((7, 0, 0, 0))["outcome"], "passed"))
    # An error inside a test set is recorded and reconciled.
    err = "T: Error During Test at /wt/test/demo_tests.jl:4\n  Got exception outside of a @test\n  ErrorException: boom\n"
    r = run((1, 0, 1, 0), err)
    results.append(check("error before assertions", (r["outcome"], r["kinds"]), ("detected", {"error": 1})))
    # A status check through a local variable is a solve-status check.
    r = run((3, 1, 0, 0), failure("IBR s_max: inside, on, outside", "status in REJECTED_STATUSES",
                                  '"LOCALLY_SOLVED" in ("LOCALLY_INFEASIBLE", "INFEASIBLE")'))
    results.append(check("status through a variable", r["kinds"], {"solve_status": 1}))
    # Numerical failures after a failed solve in the same test set are not credited.
    body = (failure("T10", 'res["termination_status"] in SOLVED_STATUSES', '"LOCALLY_INFEASIBLE" in ("LOCALLY_SOLVED", "OPTIMAL")')
            + failure("T10", "vm ≈ 1050.0", "0.99 ≈ 1050.0")
            + failure("T11", "vm ≈ 230.0", "229.0 ≈ 230.0"))
    r = run((3, 3, 0, 0), body)
    results.append(check("downstream of a failed solve", r["kinds"],
                         {"solve_status": 1, "after_failed_solve": 1, "assertion": 1}))
    results.append(check("unmatched file", classify(LOADED + "FAULTSTUDY|unmatched|x_tests.jl\nFAULTSTUDY|end|selection_failed\n", WT)["outcome"],
                         "selection_failed"))
    results.append(check("wrong source", classify("FAULTSTUDY|package|/elsewhere/src/BMOPFTools.jl\nFAULTSTUDY|counts|1|0|0|0\nFAULTSTUDY|end|finished\n", WT)["outcome"],
                         "wrong_source"))
    return results


def julia_test():
    """run_group.jl on a worktree whose test file throws before two assertions."""
    tmp = Path(tempfile.mkdtemp())
    try:
        (tmp / "test").mkdir()
        shutil.copy(ROOT / "test" / "run_selected.jl", tmp / "test" / "run_selected.jl")
        (tmp / "test" / "runtests.jl").write_text(
            'using Test\n@testset "demo" begin\n    include("demo_tests.jl")\nend\n')
        (tmp / "test" / "demo_tests.jl").write_text(
            '@testset "throws" begin\n    @test true\n    error("boom")\n    @test true\n    @test true\nend\n')
        out = subprocess.run(["julia", f"--project={ROOT / 'test'}", "--startup-file=no",
                              str(HERE / "run_group.jl"), str(tmp), "demo_tests.jl"],
                             text=True, capture_output=True).stdout
        missing = subprocess.run(["julia", f"--project={ROOT / 'test'}", "--startup-file=no",
                                  str(HERE / "run_group.jl"), str(tmp), "demo_tests.jl", "nosuch_tests.jl"],
                                 text=True, capture_output=True).stdout
    finally:
        shutil.rmtree(tmp)
    return [check("run_group totals after a throw", "FAULTSTUDY|counts|1|0|1|0" in out, True),
            check("run_group finished marker", "FAULTSTUDY|end|finished" in out, True),
            check("run_group refuses an unmatched file", "FAULTSTUDY|unmatched|nosuch_tests.jl" in missing
                  and "FAULTSTUDY|counts" not in missing, True)]


if __name__ == "__main__":
    results = classifier_tests()
    if "--julia" in sys.argv:
        results += julia_test()
    print(f"{sum(results)} of {len(results)} passed")
    sys.exit(0 if all(results) else 1)
