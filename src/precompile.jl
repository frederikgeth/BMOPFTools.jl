# precompile.jl — precompile the JSON execution and MCP paths.
#
# Without this, an MCP client waits several seconds for `initialize` and about
# twenty more for the first `bmopf_analyze` while Julia compiles the analysis
# and serialization code. The workload runs the same requests a client sends
# on the small bundled analysis recipe. It is best-effort: a failure here must
# never stop the package from loading, so it only logs at debug level.

using PrecompileTools: @setup_workload, @compile_workload

@setup_workload begin
    _precompile_case = joinpath(pkgdir(BMOPFTools), "recipes", "analyze_case", "input.json")
    _precompile_request(id, method, params) = Dict{String,Any}(
        "jsonrpc" => "2.0", "id" => id, "method" => method, "params" => params)
    @compile_workload begin
        try
            Logging.with_logger(Logging.NullLogger()) do
                handle = MCPServer.mcp_handle_request
                handle(_precompile_request(1, "initialize",
                    Dict{String,Any}("protocolVersion" => MCPServer.MCP_PROTOCOL_VERSION)))
                handle(_precompile_request(2, "tools/list", Dict{String,Any}()))
                if isfile(_precompile_case)
                    for (id, name) in ((3, "bmopf_parse"), (4, "bmopf_analyze"))
                        response = handle(_precompile_request(id, "tools/call", Dict{String,Any}(
                            "name" => name,
                            "arguments" => Dict{String,Any}("path" => _precompile_case))))
                        JSON3.write(response)
                    end
                end
            end
        catch exception
            @debug "BMOPFTools precompile workload skipped" exception
        end
    end
end
