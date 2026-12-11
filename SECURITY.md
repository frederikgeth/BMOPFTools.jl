# Security policy

## Supported versions

BMOPFTools has not yet had a registered release. Security fixes are made on
`main`. After the first registration, fixes will be made on `main` and released
as a new patch version of the latest minor release.

## Reporting a vulnerability

Please report suspected vulnerabilities privately through GitHub's
[private vulnerability reporting](https://github.com/frederikgeth/BMOPFTools.jl/security/advisories/new)
rather than in a public issue. Include the affected version or commit, a
minimal reproducer, and the impact you expect.

You can expect an acknowledgment within 14 days. Once a fix is available, the
advisory is published and the fix is noted in the changelog.

## Scope

BMOPFTools is a numerical library that reads network case files. The areas most
relevant to security are:

- **Case-file and OpenDSS parsing.** Inputs are treated as data. The package
  does not evaluate Julia code found in case files.
- **The JSON execution interface and MCP adapter** (`bin/bmopf`,
  `bin/bmopf-mcp`). The adapters expose a fixed, curated set of operations and
  do not evaluate arbitrary Julia code. The MCP adapter treats input paths as
  read-only and restricts them to the repository checkout by default, or to
  the directories listed in `BMOPFTOOLS_MCP_ALLOWED_ROOTS`. A way to reach a
  file outside the allowed directories, or to run an operation outside the
  curated set, is a vulnerability.
- **Dependencies.** Report issues in JuMP, Ipopt, PowerIO, or other
  dependencies to those projects; tell us too if BMOPFTools needs a compat
  change in response.

Incorrect numerical results are not security issues; please open a regular
issue with a minimal case and the relevant Finding codes.
