# Run outside the package/test environments: no checked-in or local Manifest is used.
using Pkg

root = normpath(joinpath(@__DIR__, ".."))
jump_version = isempty(ARGS) ? "latest" : only(ARGS)

# What a user launches from a checkout: every recipe, and the MCP launcher. They
# run with default flags in the package's own environment, which resolves to the
# versions precompiled for the core smoke test. The test suite checks what they
# return; here it is enough that they run.
function launch_smoke()
    Pkg.activate(root)
    Pkg.instantiate()
    julia = joinpath(Sys.BINDIR, Base.julia_exename())
    recipes = filter(isfile, [joinpath(dir, "recipe.jl") for dir in readdir(joinpath(root, "recipes"); join=true)])
    isempty(recipes) && error("no recipes found")
    for recipe in recipes
        @info "Launching" recipe
        occursin("\"status\"", read(`$julia --startup-file=no --project=$root $recipe`, String)) ||
            error("Recipe printed no response: $recipe")
    end
    Sys.iswindows() && return
    @info "Launching bin/bmopf-mcp"
    messages = """
        {"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-11-25"}}
        {"jsonrpc":"2.0","method":"notifications/initialized"}
        {"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"bmopf_analyze","arguments":{"path":"recipes/analyze_case/input.json"}}}
        """
    launcher = addenv(`$(joinpath(root, "bin", "bmopf-mcp"))`,
        "JULIA" => julia, "BMOPFTOOLS_MCP_ALLOWED_ROOTS" => root)
    responses = split(cd(() -> read(pipeline(launcher; stdin=IOBuffer(messages)), String), tempdir()), '\n'; keepempty=false)
    length(responses) == 2 && occursin("\"status\":\"completed\"", responses[2]) ||
        error("Unexpected responses from bin/bmopf-mcp: $responses")
end

mktempdir() do env
    Pkg.activate(env)
    Pkg.develop(PackageSpec(path=root))
    Pkg.instantiate()
    Pkg.precompile(; strict=true)
    function smoke(mode)
        cmd = `$(Base.julia_cmd()) --startup-file=no --project=$env $(joinpath(@__DIR__, "installation_smoke.jl")) $mode`
        process = run(ignorestatus(addenv(cmd, "JULIA_LOAD_PATH" => "@:@stdlib")))
        success(process) || error("Installation smoke failed: $mode")
    end
    smoke("core")
    if jump_version == "latest"
        launch_smoke()
        Pkg.activate(env)
    end
    spec = jump_version == "latest" ? PackageSpec(name="JuMP") :
        PackageSpec(name="JuMP", version=VersionNumber(jump_version))
    Pkg.add(spec)
    if jump_version != "latest"
        Pkg.pin(spec)
    end
    Pkg.precompile(; strict=true)
    smoke("jump_first")
    smoke("package_first")
    Pkg.add("Ipopt")
    Pkg.precompile(; strict=true)
    smoke("solver")
    Pkg.status()
end
