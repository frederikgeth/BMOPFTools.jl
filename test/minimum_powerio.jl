# Run the OpenDSS import and export tests with the oldest PowerIO version that
# `[compat]` allows:
#
#     julia --startup-file=no test/minimum_powerio.jl
#     julia --startup-file=no test/minimum_powerio.jl --list
#
# Every other run resolves the newest PowerIO, so a bound that is too low goes
# unnoticed there. This script reads the bound from Project.toml, pins that
# version in a temporary copy of the test environment, and leaves the
# environments of the checkout as they are.
using Pkg, TOML

include("run_selected.jl")

# The lowest version that a bound such as "0.12.6, 0.13" allows. Any form other
# than a list of versions is an ArgumentError.
oldest_version(bound) = minimum(VersionNumber(strip(entry)) for entry in split(bound, ','))

# The units of the suite that can reach PowerIO: their code (without comments)
# names it, `from_dss`, `to_dss`, a `.dss` file, or a helper of the test/*_helpers.jl files that
# calls those, or their name contains "dss" or "powerio".
const REACHES_POWERIO = r"\b(from_dss|to_dss|PowerIO|_pg_dss|diagnose_case|run_corpus|run_projection_case)\b|\.dss\b"
function powerio_units()
    units = Set(SelectiveRun.unit_names(SelectiveRun.parse_runtests()))
    selected = String[]
    function visit(ex)
        file = SelectiveRun._include_file(ex)
        name = file !== nothing ? file :
            SelectiveRun._is_macro(ex, Symbol("@testset")) ? SelectiveRun._testset_name(ex) : nothing
        if name in units
            code = file === nothing ? ex : SelectiveRun.parse_runtests(joinpath(@__DIR__, file))
            occursin(REACHES_POWERIO, string(code)) || occursin(r"dss|powerio"i, name) || return
            push!(selected, name)
        elseif ex isa Expr
            foreach(visit, ex.args)
        end
    end
    visit(SelectiveRun.parse_runtests())
    return selected
end

# The process that runs the tests, started below in the pinned environment. It
# checks the version that is really loaded.
if !isempty(ARGS) && ARGS[1] == "--run"
    let loaded = pkgversion(Base.require(Main, :PowerIO))
        loaded == VersionNumber(ARGS[2]) || error("PowerIO $loaded is loaded instead of $(ARGS[2])")
    end
    exit(SelectiveRun.main(["--exact"; ARGS[3:end]]))
end

root = normpath(joinpath(@__DIR__, ".."))
bound = TOML.parsefile(joinpath(root, "Project.toml"))["compat"]["PowerIO"]
oldest = oldest_version(bound)
units = powerio_units()

if "--list" in ARGS
    foreach(println, units)
    exit(0)
end

mktempdir() do env
    # Compile once, after the pin, and not first for the newest PowerIO.
    ENV["JULIA_PKG_PRECOMPILE_AUTO"] = "0"
    cp(joinpath(@__DIR__, "Project.toml"), joinpath(env, "Project.toml"))
    Pkg.activate(env)
    Pkg.develop(PackageSpec(path=root))
    Pkg.add(PackageSpec(name="PowerIO", version=oldest))
    Pkg.pin("PowerIO")
    Pkg.precompile()
    @info "Testing the oldest supported PowerIO" bound oldest length(units)
    command = `$(Base.julia_cmd()) --startup-file=no --project=$env $(@__FILE__) --run $oldest $units`
    process = run(ignorestatus(addenv(command, "JULIA_LOAD_PATH" => "@")))
    success(process) || error("The tests fail with PowerIO $oldest: raise the PowerIO bound in Project.toml " *
                              "and test/Project.toml, or repair the import for that version.")
end
