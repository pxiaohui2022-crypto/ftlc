#!/bin/sh
# Each command runs in its own compiler process.
set -eu
export LC_ALL=C
c=$(realpath "$1")
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
cd "$d"
build() { "$c" -fmodules -std=c++26 -fmodules-cache-path=cache "$@"; }
reject() {
    message=$1
    shift
    rc=0
    build "$@" >log 2>&1 || rc=$?
    test "$rc" -gt 0 && test "$rc" -lt 128 && grep -q "$message" log || { cat log; exit 1; }
}
cat > base.cppm <<'EOF'
module;
#define SCALE 7
export module demo.base;
export {
    constexpr int factor = SCALE;
    int tally = 0;
    const int* address() { return &factor; }
    int step() { return ++tally; }
}
EOF
cat > api.cppm <<'EOF'
export module facade;
export import demo.base;
EOF
cat > call.cpp <<'EOF'
#define SCALE 9
import facade;
import demo.base;
static_assert(factor * 6 == 42 && SCALE == 9);
int main() {
    tally = 41;
    return step()!=42 || tally!=42 || address()!=&factor;
}
EOF
reject 'compiled interface' -c api.cppm -o api.o
build -fmodule-output=base.fmi -c base.cppm -o base.o
mv base.cppm saved
build -fmodule-file=demo.base=base.fmi -c api.cppm -o api.o
build -fmodule-file=demo.base=base.fmi -O3 -MD -MF call.d -c call.cpp -o call.o
grep -q 'base.fmi' call.d
grep -q 'facade.fmi' call.d
build call.o base.o api.o -o call
./call
cp base.fmi original
reject 'conflicts' -fmodule-file=demo.base=base.fmi -c call.cpp -o ./base.fmi
cmp base.fmi original
reject 'conflicts' -fmodule-output=./same.o -c api.cppm -fmodule-file=demo.base=base.fmi -o same.o
reject 'invalid or incompatible' -fmodule-file=demo.base=cache/facade.fmi -c call.cpp -o unused.o
reject 'invalid or incompatible' -std=c++23 -fmodule-file=demo.base=base.fmi -c call.cpp -o unused.o
head -c 24 original >base.fmi
reject 'invalid or incompatible' -fmodule-file=demo.base=base.fmi -c call.cpp -o unused.o
cp original base.fmi
sed 's/tally/other/' original >base.fmi
reject 'invalid or incompatible' -fmodule-file=demo.base=base.fmi -c call.cpp -o unused.o
cp original base.fmi
printf 'export module demo.base;\nexport int x = ;\n' >base.cppm
reject 'error:' -fmodule-output=base.fmi -c base.cppm -o bad.o
cmp base.fmi original
sed 's/SCALE 7/SCALE 8/' saved >base.cppm
build -fmodule-output=base.fmi -c base.cppm -o new.o
reject 'stale module' -fmodule-file=demo.base=base.fmi -c call.cpp -o unused.o
echo 'native module cache tests passed'
