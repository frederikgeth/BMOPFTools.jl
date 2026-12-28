# Load the package with every direct dependency at the oldest version that
# `[compat]` allows:
#
#     julia +1.10 --startup-file=no test/minimum_dependencies.jl
#     julia +1.10 --startup-file=no test/minimum_dependencies.jl --list
#
# Every other run resolves the newest versions, so a bound that is too low goes
# unnoticed there. This script loads the package and parses one case. It does not
# run the test suite, so a bound can pass here and still be too low. Two other scripts cover more of one dependency:
# test/minimum_powerio.jl (import tests) and test/fresh_install.jl (JuMP).
#
# Run it with the oldest supported Julia: old versions of a dependency need not
# support a newer Julia.
using Pkg, TOML

const ROOT = normpath(joinpath(@__DIR__, ".."))
const PROJECT = TOML.parsefile(joinpath(ROOT, "Project.toml"))

# Oldest registered version of a package that `bound` allows and that is not
# yanked. A bound such as "1" can start below the first registered version.
function oldest_version(name, uuid, bound)
    allowed = Pkg.Types.semver_spec(bound)
    versions = VersionNumber[]
    for registry in Pkg.Registry.reachable_registries()
        entry = get(registry, Base.UUID(uuid), nothing)
        entry === nothing && continue
        info = Pkg.Registry.registry_info(entry)
        append!(versions, (v for v in keys(info.version_info) if v in allowed && !Pkg.Registry.isyanked(info, v)))
    end
    isempty(versions) && error("no registered version of $name satisfies \"$bound\"")
    return minimum(versions)
end

# Standard libraries come with Julia, so they have no version to pin.
const OLDEST = [PackageSpec(name=name, version=oldest_version(name, uuid, PROJECT["compat"][name]))
                for (name, uuid) in sort!(collect(PROJECT["deps"])) if !Pkg.Types.is_stdlib(Base.UUID(uuid))]

if "--list" in ARGS
    foreach(p -> println(p.name, " ", p.version), OLDEST)
    exit(0)
end

mktempdir() do env
    ENV["JULIA_PKG_PRECOMPILE_AUTO"] = "0"
    # Skip the workload of src/precompile.jl: compiling it takes longer than the
    # rest of this script, and its failures are not reported.
    write(joinpath(env, "LocalPreferences.toml"), "[BMOPFTools]\nprecompile_workload = false\n")
    Pkg.activate(env)
    Pkg.develop(PackageSpec(path=ROOT))
    Pkg.add(OLDEST)
    Pkg.pin([PackageSpec(name=p.name) for p in OLDEST])
    Pkg.status()
    Pkg.precompile(; strict=true)
    code = """using BMOPFTools; parse_bmopf(joinpath(pkgdir(BMOPFTools), "recipes", "analyze_case", "input.json"))"""
    command = `$(Base.julia_cmd()) --startup-file=no --project=$env -e $code`
    process = run(ignorestatus(addenv(command, "JULIA_LOAD_PATH" => "@")))
    success(process) || error("The package fails with the oldest versions of its dependencies: " *
                              "raise the bound at fault in Project.toml.")
end
