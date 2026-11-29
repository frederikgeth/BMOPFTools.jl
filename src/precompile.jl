# precompile.jl — precompile the JSON execution and MCP paths.
#
# Without this, an MCP client waits several seconds for `initialize` and about
# twenty more for the first `bmopf_analyze` while Julia compiles the analysis
# and serialization code. The workload runs the requests a client sends on
# small bundled cases: a BMOPF network, one with bus coordinates (spatial
# analysis), and an OpenDSS deck. It is best-effort: a failure here must never
# stop the package from loading, so it only logs at debug level.

using PrecompileTools: @setup_workload, @compile_workload

@setup_workload begin
    _precompile_case = joinpath(pkgdir(BMOPFTools), "recipes", "analyze_case", "input.json")
    _precompile_spatial = joinpath(pkgdir(BMOPFTools), "test", "data", "spatial_shared_infrastructure.json")
    _precompile_deck = joinpath(pkgdir(BMOPFTools), "test", "data", "SWER", "Master.dss")
    _precompile_request(id, method, params) = Dict{String,Any}(
        "jsonrpc" => "2.0", "id" => id, "method" => method, "params" => params)
    @compile_workload begin
        try
            Logging.with_logger(Logging.NullLogger()) do
                handle = MCPServer.mcp_handle_request
                handle(_precompile_request(1, "initialize",
                    Dict{String,Any}("protocolVersion" => MCPServer.MCP_PROTOCOL_VERSION)))
                handle(_precompile_request(2, "tools/list", Dict{String,Any}()))
                calls = [(3, "bmopf_parse", _precompile_case), (4, "bmopf_analyze", _precompile_case),
                         (5, "bmopf_analyze", _precompile_spatial), (6, "bmopf_analyze", _precompile_deck)]
                for (id, name, path) in calls
                    isfile(path) || continue
                    response = handle(_precompile_request(id, "tools/call", Dict{String,Any}(
                        "name" => name, "arguments" => Dict{String,Any}("path" => path))))
                    JSON3.write(response)
                end
            end
        catch exception
            @debug "BMOPFTools precompile workload skipped" exception
        end
    end
end
