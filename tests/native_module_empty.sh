#!/bin/sh
set -eu
export LC_ALL=C
c=$(realpath "$(command -v "$1")")
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
cd "$d"
build() { "$c" -std=c++26 -fmodules "$@"; }
cat > api.hpp <<'EOF'
#define WIDTH 42
struct Item { int value; };
template<class T> constexpr int get(T x) { return x.value; }
EOF
build -fmodule-header -x c++-header api.hpp
cat > types.cpp <<'EOF'
import "api.hpp";
static_assert(WIDTH==42 && sizeof(Item)==sizeof(int));
using Value=Item;
EOF
cat > only.cpp <<'EOF'
struct Forward;
template<class T> T identity(T t) { return t; }
EOF
: > empty.cpp
for unit in types only empty; do
    build -c "$unit.cpp" -o "$unit.o"
    readelf -h "$unit.o" | grep -q 'Type:.*REL'
    test -z "$(nm -g --defined-only "$unit.o")"
done
echo 'int main(){return 0;}' > main.cpp
build main.cpp empty.o types.o only.o -o run
./run
echo 'import "api.hpp";
static_assert(WIDTH!=42);' > bad.cpp
if build -c bad.cpp -o bad.o >err 2>&1; then echo 'ignored static assertion'; exit 1; fi
grep -q 'error:.*static assertion' err || { cat err; exit 1; }
echo 'native module declaration-only tests passed'
