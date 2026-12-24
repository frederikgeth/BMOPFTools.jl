# Run the OpenDSS import tests with the oldest PowerIO version that `[compat]`
# allows:
#
#     julia --startup-file=no test/minimum_powerio.jl
#
# Every other run resolves the newest PowerIO, so a bound that is too low goes
# unnoticed there. This script reads the bound from Project.toml, pins that
# version in a temporary copy of the test environment, and leaves the
# environments of the checkout as they are.
using Pkg, TOML

# Substrings of test-set and file names, as for run_selected.jl: the tests that
# read or write OpenDSS decks through PowerIO.
const PATTERNS = ["dss", "powerio", "disabled_equipment", "open_delta_load", "powerflow_comparison",
                  "pvsystem_import", "roundtrip", "transformer_interoperability"]

root = normpath(joinpath(@__DIR__, ".."))
bound = TOML.parsefile(joinpath(root, "Project.toml"))["compat"]["PowerIO"]
oldest = VersionNumber(strip(first(split(bound, ','))))

mktempdir() do env
    # Compile once, after the pin, and not first for the newest PowerIO.
    ENV["JULIA_PKG_PRECOMPILE_AUTO"] = "0"
    cp(joinpath(@__DIR__, "Project.toml"), joinpath(env, "Project.toml"))
    Pkg.activate(env)
    Pkg.develop(PackageSpec(path=root))
    Pkg.add(PackageSpec(name="PowerIO", version=oldest))
    Pkg.pin("PowerIO")
    Pkg.precompile()
    @info "Testing the oldest supported PowerIO" bound oldest
    command = `$(Base.julia_cmd()) --startup-file=no --project=$env $(joinpath(@__DIR__, "run_selected.jl")) $PATTERNS`
    process = run(ignorestatus(addenv(command, "JULIA_LOAD_PATH" => "@")))
    success(process) || error("The tests fail with PowerIO $oldest: raise the PowerIO bound in Project.toml " *
                              "and test/Project.toml, or repair the import for that version.")
end
