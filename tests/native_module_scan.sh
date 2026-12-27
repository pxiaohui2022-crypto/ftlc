#!/bin/sh
# A header unit can affect which named imports are active during scanning.
set -eu
export LC_ALL=C
c=$(realpath "$(command -v "$1")")
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
cd "$d"
scan() (
    compiler=$1
    mkdir "$2"
    cd "$2"
    build() { "$compiler" -std=c++26 -fmodules-ts "$@"; }
    deps() {
        build -E -MD -MF dep.d -fdeps-format=p1689r5 -fdeps-target=test.o \
              -fdeps-file=deps.json "$@" -o dep.ii
    }
    echo '#define ACTIVE 1' >flags.hpp
    echo 'export module api;
export import "flags.hpp";
#if ACTIVE
import enabled;
#else
import wrong;
#endif' >api.cppm
    if deps api.cppm >err 2>&1; then exit 1; fi
    grep -q 'flags.hpp' err
    deps -x c++-header flags.hpp
    cp deps.json header.json
    build -x c++-header flags.hpp
    deps api.cppm
    grep -q 'flags.hpp' dep.ii
    python3 - <<'PY'
import json
from pathlib import Path
for name, provider, requires in [
    ("header.json", "./flags.hpp", []),
    ("deps.json", "api", ["./flags.hpp", "enabled"]),
]:
    rule, = json.loads(Path(name).read_text())["rules"]
    assert rule["primary-output"] == "test.o", rule
    assert rule["provides"] == [{"logical-name": provider, "is-interface": True}], rule
    assert sorted(r["logical-name"] for r in rule["requires"]) == requires, rule
PY
    if [ "$2" = native ]; then
        grep -q '.fmi' dep.d
        test ! -e .ftlc-modules/api.fmi
        echo 'export module data;
export inline constexpr int n=42;' > data.cppm
        build -fmodule-only -c data.cppm
        test -s .ftlc-modules/data.fmi && test ! -e data.o
        echo 'import data;
int main(){return n!=42;}' > use.cpp
        build -c use.cpp -o use.o
        build -c data.cppm -o data.o
        build use.o data.o -o use
        ./use
    fi
)
scan "$c" native
if [ "$#" -gt 1 ]; then scan "$(realpath "$(command -v "$2")")" reference; fi
echo 'native module scan tests passed'
