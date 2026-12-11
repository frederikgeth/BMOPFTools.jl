- MCP adapter (`bin/bmopf-mcp`):
  - Relative tool paths resolved against the server process's working
    directory, which the MCP client chooses, so a path such as
    `recipes/analyze_case/input.json` failed unless the client happened to
    launch the server in the checkout. They now resolve against the first
    allowed root, and a missing file reports where it looked.
  - `bmopf_analyze` and `bmopf_verify_solution` return the severity summary
    and every Finding without the per-section data by default
    (`"detail": "summary"`), because that data is tens of kilobytes even for
    toy cases and enters the model's context; `bmopf_verify_solution` always
    keeps `result.results.verdict`. `result_sections` selects sections and
    `"detail": "full"` restores all of them; `max_list_items` then bounds
    what remains. `execute_analysis` and `execute_solution_verification` gain
    `result_sections` (default: all), and the CLI `analyze-case` and
    `verify-solution` gain `--detail full|summary` and a repeatable
    `--section NAME`. An unknown section is an error listing the available
    ones.
  - `config_path` (CLI `--config`) deep-merges a TOML file over
    `config/default.toml` for analysis and solution verification, strictly
    checked by `load_config`; this is how a caller changes the `[solution]`
    acceptance tolerances. The MCP server allowlists the file and the CLI and
    MCP adapters hash it into the response inputs with role `config`.
    `spatial_enabled` and `terminal_usage_ledger` take precedence over the
    file.
  - New read-only resources `bmopf://schemas/opf-solution`,
    `bmopf://schemas/config` and `bmopf://config/default` serve the solution
    exchange schema, the configuration schema and the packaged defaults, and
    `bmopf://examples` lists the bundled BMOPF, OpenDSS and solution exchange
    cases with ready tool arguments. The server instructions and tool
    descriptions state that no tool runs a solver and that a verification is
    read from its verdict.
  - Tools carry titles, read-only/non-destructive annotations, and a
    description for every argument. Tool error messages keep only their first
    line (parser errors echoed file contents), batch arrays get JSON-RPC
    `-32600` instead of a parse error, and a misconfigured
    `BMOPFTOOLS_MCP_ALLOWED_ROOTS` stops the server at startup with a message
    on stderr instead of failing every call.
  - The server moved from `scripts/bmopf_mcp.jl` into the package as
    `BMOPFTools.MCPServer`, with a PrecompileTools workload over the MCP,
    analysis, spatial, OpenDSS-import and solution-verification paths. The
    first `initialize`, analysis and verification of the bundled cases take
    under 0.3 s instead of about 9, 23 and 6 s; package precompilation takes
    about 40 s longer, which the PrecompileTools preference
    `precompile_workload = false` skips. `bin/bmopf-mcp` is unchanged for
    users and honors a `JULIA` override for clients without `julia` on
    `PATH`.
  - Installable without a checkout as the `bmopf-mcp` Pkg app (Julia 1.12+,
    `pkg> app add`), or runnable as `julia -m BMOPFTools.MCPServer`.
  - Case arguments of the CLI and MCP adapters accept OpenDSS decks (`.dss`,
    read with `from_dss`) as well as BMOPF JSON, so a user with a `Master.dss`
    can validate it directly; conversion diagnostics appear as Findings.
    Files the deck refers to are hashed into the response inputs, the MCP
    server refuses a deck whose files resolve outside the allowed roots, and a
    failed conversion reports `dss_conversion_error` with PowerIO's
    diagnostics instead of a bare "parse failed". A test checks that neither
    the include scan nor PowerIO's reader follows `cd` or `set datapath`.
  - A test launches the server as a child process (both through
    `julia -e` and `bin/bmopf-mcp`) and checks the stdio protocol end to end.
  - A committed `.mcp.json` registers the server for Claude Code opened in
    the checkout. The docs give ready-to-paste Claude Desktop and Codex
    configurations and startup-timeout advice, and no longer claim that the
    ChatGPT desktop app can launch local stdio servers.
