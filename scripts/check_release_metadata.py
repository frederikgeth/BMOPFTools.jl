#!/usr/bin/env python3
"""Check the bundled-schema fingerprint and public dependency bounds (Python 3.11+)."""
import hashlib
import json
from pathlib import Path
import tomllib

root = Path(__file__).resolve().parents[1]
project = tomllib.loads((root / "Project.toml").read_text())
snapshot = tomllib.loads((root / "schemas/bundled-schema.toml").read_text())
schema = root / snapshot["path"]
assert hashlib.sha256(schema.read_bytes()).hexdigest() == snapshot["sha256"], (
    "Bundled schema changed: review its provenance and update schemas/bundled-schema.toml"
)
assert json.loads(schema.read_text())["version"] == snapshot["schema_version"]
for name in project.get("deps", {}) | project.get("weakdeps", {}):
    assert name in project["compat"], f"Missing compatibility declaration for {name}"
assert "julia" in project["compat"]
powerio = project["compat"]["PowerIO"]
assert tomllib.loads((root / "test/Project.toml").read_text())["compat"]["PowerIO"] == powerio, (
    "Project.toml and test/Project.toml declare different PowerIO bounds"
)
# The lowest version that a bound such as "0.12.6, 0.13" allows, as in test/minimum_powerio.jl.
oldest = min((entry.strip() for entry in powerio.split(",")), key=lambda v: tuple(map(int, v.split("."))))
conversion = (root / "docs/src/conversion.md").read_text()
for statement in (f"requires **{oldest} or later", f"minimum supported PowerIO version is {oldest}.",
                  f"[{oldest} Julia release notes](https://github.com/eigenergy/PowerIO.jl/releases/tag/v{oldest})"):
    assert statement in conversion, f"docs/src/conversion.md does not state the PowerIO bound: {statement}"
for path in ("test/data/LV", "test/data/MV", "test/data/MVLVmeshed", "test/data/ENWL",
             "test/data/Master.dss", "examples/lv1_14bus.json"):
    assert not (root / path).exists(), f"External dataset was reintroduced: {path}"
print("Release metadata: schema fingerprint, dependency declarations, and external dataset paths pass")
