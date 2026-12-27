#!/bin/sh
set -eu
export LC_ALL=C
c=$(realpath "$(command -v "$1")")
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
cd "$d"
build() { "$c" -std=c++26 -fmodules-ts "$@"; }
reject() {
    pat=$1
    shift
    rc=0
    build "$@" >err 2>&1 || rc=$?
    test "$rc" -gt 0 && test "$rc" -lt 128 && grep -q "$pat" err || { cat err; exit 1; }
}
cat >mapper <<'EOF'
other $root ignored
other core ignored.gcm
first $root cache dir
first core core.gcm
first api api.gcm
client $root cache dir
client api api.gcm
EOF
echo 'export module core;
export constexpr int n=42;' >core.in
echo 'export module api;
export import core;' >api.in
echo 'import api;
int main(){return n!=42;}' >client.in
build -fmodule-mapper=mapper?first -x c++ -c core.in -o core.o
build -fmodule-mapper=mapper?first -xc++ -c api.in -o api.o
test -s "cache dir/core.gcm" && test -s "cache dir/api.gcm"
build -fmodule-mapper=mapper?client -xc++ -MD -MF client.d -c client.in -o client.o
grep -Fq 'mapper' client.d
grep -Fq 'core.gcm' client.d
build client.o api.o core.o -o app
./app
reject 'no entry' -fmodule-mapper=mapper?client -xc++ -c core.in -o bad.o
reject 'only file-based' '-fmodule-mapper=|unsupported' -xc++ -c core.in -o bad.o
reject 'cannot read module mapper' -fmodule-mapper=missing -xc++ -c core.in -o bad.o
echo 'first core bad.gcm' >>mapper
reject 'duplicate' -fmodule-mapper=mapper?first -xc++ -c core.in -o bad.o
mv "cache dir/core.gcm" moved.gcm
reject 'compiled interface' -fmodule-mapper=mapper?client -xc++ -c client.in -o bad.o
build -fmodule-mapper=mapper?client -fmodule-file=core=moved.gcm -xc++ -c client.in -o client.o
build client.o api.o core.o -o moved
./moved
echo '$root cache
./leaf.hpp leaf.gcm
facade facade.gcm' >provider
echo '$root cache
facade facade.gcm' >consumer
echo 'inline constexpr int value=42;' >leaf.hpp
build -fmodule-mapper=provider -x c++-header leaf.hpp
echo 'export module facade;
export import "leaf.hpp";' >facade.cppm
build -fmodule-mapper=provider -c facade.cppm -o facade.o
echo 'import facade;
int main(){return value!=42;}' >main.cpp
CXX_MODULE_MAPPER=consumer build main.cpp facade.o -o mapped
./mapped
mv cache/leaf.gcm relocated.gcm
reject 'compiled interface' -fmodule-mapper=consumer -c main.cpp -o bad.o
echo "./leaf.hpp $PWD/relocated.gcm" >>consumer
build -fmodule-mapper=consumer main.cpp facade.o -o relocated
./relocated
echo 'native module mapper tests passed'
