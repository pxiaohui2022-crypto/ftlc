#!/bin/sh
set -eu
c=$(realpath "$1")
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
cd "$d"
# Optional P1689_CXX=g++-16 checks the same well-formed cases against GCC.
python3 - "$c" <<'PY'
import json
import os
from pathlib import Path
import subprocess
import sys

ftlc = sys.argv[1]
reference = os.environ.get("P1689_CXX")
Path("config.h").write_text("#define ENABLE_DETAIL 1\n")

def scan(compiler, text, target="unit.o", flag="-fmodules", file="unit.cppm"):
    Path(file).write_text(text + "\n")
    Path("deps.json").unlink(missing_ok=True)
    args = [compiler, "-std=c++26", "-E", "-MD", "-MF", "unit.d", flag,
            "-fdeps-format=p1689r5", "-fdeps-file=deps.json",
            "-fdeps-target=" + target, file, "-o", "unit.ii"]
    subprocess.run(args, check=True)
    data = json.loads(Path("deps.json").read_text())
    assert data["version"] == data["revision"] == 0, data
    rule, = data["rules"]
    assert rule["primary-output"] == target, rule
    provides = [(p["logical-name"], p["is-interface"]) for p in rule.get("provides", [])]
    imports = sorted(m["logical-name"] for m in rule["requires"])
    return provides, imports

cases = [
    ("""module;
#include "config.h"
export module demo.core;
#if ENABLE_DETAIL
export import :detail.types;
#else
import disabled;
#endif
import other.lib;
export import api;
import other.lib;
""", [("demo.core", True)], ["demo.core:detail.types", "other.lib", "api"]),
    ("export module demo.core:detail.types;\nimport :common;",
     [("demo.core:detail.types", True)], ["demo.core:common"]),
    ("module demo.core:internal;\nimport :detail.types;\nimport other.lib;",
     [("demo.core:internal", False)], ["demo.core:detail.types", "other.lib"]),
    ("module demo.core;\nimport :internal;", [], ["demo.core", "demo.core:internal"]),
    ("import demo.core;\nimport std.compat;", [], ["demo.core", "std.compat"]),
    ("export module m [[vendor::tag]];\nimport dep [[vendor::tag(1)]];",
     [("m", True)], ["dep"]),
    ("#define DEP demo.lib\nimport DEP;", [], ["demo.lib"]),
    ('// import falsehood;\nconst char *s = "export module fake;";\nint module, import;', [], []),
]
for source, provides, imports in cases:
    expected = provides, sorted(imports)
    for compiler in [ftlc] + ([reference] if reference else []):
        actual = scan(compiler, source)
        assert actual == expected, (compiler, source, actual, expected)

# A private fragment has no additional module identity.
assert scan(ftlc, "export module m;\nmodule :private;") == ([("m", True)], [])
# Reject lookalikes, including malformed declarations in nested scopes.
assert scan(ftlc, r'''
/* export module made.up; */
const char *s = R"(
import made.up;
)";
void f() {
    import nested;
}
import(x);
import bad();
import :orphan;
import wrong:part;
int x; import not_at_start;
#if 0
export module disabled;
import disabled;
#endif
''') == ([], [])
assert scan(ftlc, "import good;", 'a"b\\c\td\ne\r\x01.o', "-fmodules-ts") == ([], ["good"])

# Syntax checking must not publish an interface.
Path("module.cppm").write_text("export module demo;\n")
subprocess.run([ftlc, "-std=c++26", "-fmodules", "-fsyntax-only", "module.cppm"], check=True)
assert not Path(".ftlc-modules/demo.fmi").exists()
Path("module.cppm").write_text("import missing;\n")
bad = subprocess.run([ftlc, "-std=c++26", "-fmodules", "-fsyntax-only", "module.cppm"],
                     capture_output=True, text=True)
assert bad.returncode != 0 and "compiled interface" in bad.stderr, bad
print("P1689 named-module dependency tests passed")
PY
