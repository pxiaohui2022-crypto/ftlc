#!/bin/sh
set -eu
export LC_ALL=C
c=$(realpath "$(command -v "$1")")
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
cd "$d"
build() { "$c" -std=c++26 -fmodules -fmodules-cache-path=cache "$@"; }
reject() {
    pattern=$1
    shift
    rc=0
    build "$@" >err 2>&1 || rc=$?
    test "$rc" -gt 0 && test "$rc" -lt 128 && grep -q "$pattern" err || { cat err; exit 1; }
}
mkdir inc
cat > inc/detail.hpp <<'EOF'
#define SUM(a,b) ((a)+(b))
#define OLD_NAME 17
#undef OLD_NAME
struct Item { int n; };
EOF
cat > inc/unit.hpp <<'EOF'
#pragma once
#include "detail.hpp"
#define HEADER_FLAG 1
#define GET_VALUE(v) SUM(v,35)
#define JOIN(a,b) a##b
inline constexpr int config=CFG;
template<class T> constexpr T sum(T a,T b) { return a+b; }
inline int extract(Item i) { return i.n+config; }
EOF
cat > main.cpp <<'EOF'
#define CFG 2
#if defined(HEADER_FLAG)
#error header macro visible before import
#endif
#if 0
import "missing.hpp";
#endif
import <unit.hpp>;
import "inc/unit.hpp";
#if CFG!=2 || HEADER_FLAG!=1 || GET_VALUE(7)!=42
#error wrong imported macro state
#endif
#ifdef OLD_NAME
#error undefined macro leaked
#endif
static_assert(config==7 && sum(2,3)==5);
int main() { Item i{35}; int abc=42; return extract(i)!=JOIN(a,bc); }
EOF
reject 'requires a compiled interface' -Iinc -c main.cpp -o main.o
build -fmodule-header -x c++-header -DCFG=7 -MD -MF header.d inc/unit.hpp
set -- cache/*.fmi
test "$#" = 1 && test -s "$1"
file=$1
grep -Fq "$file" header.d
grep -Fq 'detail.hpp' header.d
cp "$file" original
# The importer must use the built declaration and macro records. A textual
# include of the current file would fail, as would re-expanding CFG there.
echo '#error header source was reopened' >inc/unit.hpp
build -Iinc -MD -MF main.d -c main.cpp -o main.o
grep -Fq "$file" main.d
build main.o -o run
./run
reject 'header source was reopened' -fmodule-header -x c++-header inc/unit.hpp
cmp original "$file"
reject 'invalid or incompatible' -Iinc -std=c++23 -c main.cpp -o bad.o
reject 'conflicts' -Iinc -c main.cpp -o "$file"
cmp original "$file"
sed 's/HEADER_FLAG 1/HEADER_FLAG 0/' original >"$file"
reject 'invalid or incompatible' -Iinc -c main.cpp -o bad.o
head -c 30 original >"$file"
reject 'invalid or incompatible' -Iinc -c main.cpp -o bad.o
cp original "$file"
echo '#define HEADER_FLAG 9
import "inc/unit.hpp";
int value=HEADER_FLAG;' > conflict.cpp
reject 'conflicting macro' -c conflict.cpp -o bad.o
echo '#define ONLY_MACROS 42' > flags.hpp
build -fmodule-header -o flags.fmi flags.hpp
echo 'import "flags.hpp";
int main(){return ONLY_MACROS!=42;}' > flags.cpp
build -fmodule-file=flags.hpp=flags.fmi flags.cpp -o flags
./flags
reject 'invalid or incompatible' -fmodule-file=flags.hpp="$file" -c flags.cpp -o bad.o
echo 'native header unit tests passed'
