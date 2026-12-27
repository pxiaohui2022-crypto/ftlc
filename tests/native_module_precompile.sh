#!/bin/sh
# Optional second argument checks the two-phase CLI against Clang.
set -eu
export LC_ALL=C
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
two_phase() (
    c=$(command -v "$1")
    case "$c" in /*) ;; *) c="$PWD/$c" ;; esac
    mkdir "$d/$2"
    cd "$d/$2"
    compile() { "$c" -std=c++26 "$@"; }
    reject() {
        pattern=$1
        shift
        rc=0
        compile "$@" >err 2>&1 || rc=$?
        test "$rc" -gt 0 && test "$rc" -lt 128 && grep -q "$pattern" err || { cat err; exit 1; }
    }
    mkdir 'source headers' 'other headers'
    echo '#define OFFSET (SEED + 5)' >'source headers/offset.hpp'
    echo '#error reprocessed a precompiled header' >'other headers/offset.hpp'
    echo 'module;
#include "offset.hpp"
export module mod:math;
export int answer(int x){ return OFFSET+x; }' >math.cppm
    echo 'export module mod;
export import :math;
export int call(int x) {return answer(x);}' >api.cppm
    echo 'import mod;
int main(){return answer(7)!=42 || call(7)!=42;}' >main.cpp
    compile --precompile '-Isource headers' -DSEED=30 math.cppm -o mod-math.pcm
    compile --precompile -fprebuilt-module-path=. api.cppm -o mod.pcm
    if [ "$2" = native ]; then
        mv math.cppm math.saved
        mv api.cppm api.saved
    fi
    for opt in -O0 -O3; do
        compile "$opt" '-Iother headers' -DSEED=11 -c mod-math.pcm -o part.o
        compile "$opt" -fprebuilt-module-path=. -c mod.pcm -o api.o
        compile "$opt" -fprebuilt-module-path=. main.cpp part.o api.o -o app
        ./app
    done
    if [ "$2" = native ]; then
        compile -fmodule-file=mod.pcm -fmodule-file=mod-math.pcm main.cpp part.o api.o -o eager
        ./eager
        reject 'invalid or incompatible' -std=c++23 -c mod-math.pcm -o bad.o
        head -c 32 mod.pcm >bad.pcm
        reject 'invalid or incompatible' -c bad.pcm -o bad.o
        sed 's/int x/long x/' math.saved >new.cpp
        compile --precompile -x c++-module '-Isource headers' -DSEED=30 new.cpp -o mod-math.pcm
        reject 'stale precompiled module' -fprebuilt-module-path=. -c mod.pcm -o bad.o
        reject 'stale module' -fprebuilt-module-path=. -c main.cpp -o bad.o
        mkdir out
        echo 'export module util;
export int result(){ return 42; }' >util.cppm
        compile -c -fmodule-output util.cppm -o out/util.o
        test -s out/util.pcm
        echo 'import util;
int main(){return result()!=42;}' >user.cpp
        compile -fprebuilt-module-path=out user.cpp out/util.o -o one
        ./one
        compile -c -fmodule-output=out/custom.pcm util.cppm -o out/custom.o
        compile -c out/custom.pcm -o rebuilt.o
        compile -fmodule-file=util=out/custom.pcm user.cpp rebuilt.o -o explicit
        ./explicit
        echo '#define OFFSET 35
inline constexpr int sum(int x){return OFFSET+x;}' >value.hpp
        compile -fmodule-header=user value.hpp -o flags.pcm
        echo 'export module H;
export import "value.hpp";
export int call(int n){return sum(n);}' >header.cppm
        compile --precompile -fmodule-file=flags.pcm header.cppm -o H.pcm
        mv header.cppm header.saved
        mv value.hpp value.saved
        compile -fmodule-file=flags.pcm -c H.pcm -o header.o
        echo 'import H;
int main(){return sum(7)!=42 || call(7)!=42;}' >header.cpp
        compile -fmodule-file=flags.pcm -fprebuilt-module-path=. header.cpp header.o -o nested
        ./nested
    fi
)
two_phase "$1" native
if [ "$#" -gt 1 ]; then two_phase "$2" clang; fi
echo 'native two-phase module tests passed'
