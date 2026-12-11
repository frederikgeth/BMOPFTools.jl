#!/usr/bin/env julia

# Thin launcher for the MCP stdio server, which lives in the package as
# `BMOPFTools.MCPServer` so that it is precompiled and installable as the
# `bmopf-mcp` Pkg app. See docs/src/execution_interface.md.

using BMOPFTools

if abspath(PROGRAM_FILE) == @__FILE__
    exit(BMOPFTools.MCPServer.main())
end
