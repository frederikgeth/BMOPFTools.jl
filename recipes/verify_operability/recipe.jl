using BMOPFTools
using JSON3
using SHA

# Two solved points of one two-bus case: the high-voltage root and the
# low-voltage root of the same load. Both solve the circuit equations, and the
# feasibility verdict accepts both. The operability check tells them apart.
root = normpath(joinpath(@__DIR__, "..", ".."))
fixture = joinpath(root, "test", "fixtures", "negative", "operability-low-voltage-root")
case_path = joinpath(fixture, "case.json")
input(role, path) = Dict{String,Any}("role" => role, "path" => relpath(path, root),
                                     "sha256" => bytes2hex(sha256(read(path))))

function verify(result_file)
    result_path = joinpath(fixture, result_file)
    execute_solution_verification(parse_bmopf(case_path), read_result(result_path);
        operability=true, inputs=[input("case", case_path), input("result", result_path)])
end
codes(response) = Set(String(f["code"]) for f in response["result"]["findings"])

high = verify("result-high-root.json")
low = verify("result-low-root.json")
for response in (high, low)
    response["status"] == "completed" || error("solution verification did not complete")
    response["request"]["parameters"]["operability"] == true ||
        error("the request does not echo operability = true")
end

# The feasibility verdict cannot tell the roots apart: neither fails a check.
# (The results carry voltages only, so the verdict is indeterminate rather
# than passed; the operability block never changes it.)
for response in (high, low)
    feasibility = response["result"]["results"]["verdict"]["feasibility"]
    feasibility["status"] == "indeterminate" && isempty(feasibility["failing_codes"]) ||
        error("feasibility of a voltage-only root is not indeterminate without failures")
    "W.SOL.INCOMPLETE_RESULT" in codes(response) ||
        error("the voltage-only result is not reported as incomplete")
end

op_high = high["result"]["results"]["verdict"]["operability"]
op_low = low["result"]["results"]["verdict"]["operability"]
op_high["regular"] == true && op_low["regular"] == true ||
    error("both roots should be regular points of the frozen-dispatch equations")
op_high["tier"] == "no_load_connected" && op_low["tier"] == "local_uniqueness" ||
    error("the tiers do not separate the roots")
"I.SOL.OPERABILITY_NO_LOAD_CONNECTED" in codes(high) ||
    error("the high-voltage root is not certified as connected to the no-load solution")
"W.SOL.OPERABILITY_OUTSIDE_CERTIFIED_REGION" in codes(low) ||
    error("the low-voltage root is not flagged outside the certified region")
"W.SOL.OPERABILITY_OUTSIDE_CERTIFIED_REGION" in codes(high) &&
    error("the high-voltage root is flagged outside the certified region")

JSON3.pretty(stdout, low, JSON3.AlignmentContext(; indent=UInt16(2)))
println()
