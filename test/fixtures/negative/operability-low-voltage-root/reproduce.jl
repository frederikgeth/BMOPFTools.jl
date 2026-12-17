# The low-voltage root of a two-bus constant-power case solves the circuit
# equations and has a regular Jacobian, yet it is not the solution connected
# to no load: the certificate excludes it. The high root is certified.
using BMOPFTools
import JSON3

here = @__DIR__
load(name) = JSON3.read(read(joinpath(here, name), String), Dict{String,Any})
case = load("case.json")
for name in ("result-low-root.json", "result-high-root.json")
    op = check_operability(case, load(name))
    println(name, ": tier = ", op["tier"], ", certificate = ", op["certificate"]["outcome"],
            ", findings = ", sort([f["code"] for f in op["findings"]]))
end
