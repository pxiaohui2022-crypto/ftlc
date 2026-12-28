#!/bin/sh
set -eu
export LC_ALL=C
c=$(realpath "$1")
host=${CXX:-g++}
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
cd "$d"
cat >api.h <<'EOF'
namespace lib {
template<class T> int choose(T){return 1;}
namespace a { int choose(double){return 2;} }
namespace b { int choose(float){return 3;} }
using a::choose;
using b::choose;
}
EOF
cat >mixed.cpp <<'EOF'
module;
#include "api.h"
export module mixed;
export namespace api {using lib::choose;}
export namespace lib {using lib::choose;}
EOF
cat >checks.h <<'EOF'
int main(){
    if(lib::choose(3)!=1 || lib::choose(3.5)!=2 || lib::choose(3.5f)!=3)return 1;
    if(api::choose(3)!=1 || api::choose(3.5)!=2 || api::choose(3.5f)!=3)return 2;
    return api::choose<double>(3.5)!=1 || lib::choose<float>(2.5f)!=1;
}
EOF
cat >user.cpp <<'EOF'
import mixed;
#include "checks.h"
EOF
cat >plain.cpp <<'EOF'
#include "api.h"
namespace api {using lib::choose;}
#include "checks.h"
EOF
for opt in -O0 -O3; do
    "$c" --native-link -fnative-cxx -std=c++23 "$opt" plain.cpp -o plain
    ./plain
    for unit in mixed user; do
        "$host" -std=c++23 -fmodules-ts "$opt" -c "$unit.cpp" -o "$unit.g.o"
        "$c" -std=c++23 -fmodules "$opt" -c "$unit.cpp" -o "$unit.f.o"
    done
    for provider in g f; do
        for user in g f; do
            "$host" "mixed.$provider.o" "user.$user.o" -o run
            ./run
        done
    done
done
# Exporting overloads must not expose their original private namespaces.
echo 'import mixed; int n=lib::b::choose(2.5f);' >bad.cpp
if "$c" -std=c++23 -fmodules -c bad.cpp -o bad.o 2>err; then exit 1; fi
grep -q 'error:' err
echo 'namespace using-declaration overload tests passed'
