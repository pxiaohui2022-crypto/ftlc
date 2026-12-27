#!/bin/sh
set -eu
export LC_ALL=C
c=$(realpath "$1")
host=${CXX:-g++}
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
cd "$d"
build() { "$c" -std=c++23 -fmodules "$@"; }
cat > note.cpp <<'EOC'
#include <cstdio>
extern "C" int note(int i){ std::printf("%d,",i); return i; }
EOC
cat > store.cpp <<'EOC'
export module store;
extern "C" int note(int);
export namespace lib {
struct Marker {
    int n;
    Marker(int i):n(i){note(n);}
    ~Marker(){note(-n);}
};
struct State {
    inline static int first = note(1);
    inline static Marker marker{2};
    static int local;
    static int remote;
    static Marker other;
    static constexpr int k = 10;
    struct Nested { inline static int depth=note(3); };
};
int State::local=note(4);
int* addr(){return &State::first;}
const int* kaddr(){return &State::k;}
int read();
}
EOC
cat > def.cpp <<'EOC'
module store;
extern "C" int note(int);
namespace lib {
int State::remote=note(5);
Marker State::other(6);
int read(){return State::remote+State::local+State::marker.n+State::other.n;}
}
EOC
cat > call.cpp <<'EOC'
import store;
extern "C" int note(int);
static_assert(lib::State::k==10);
int main() {
    note(7);
    if (lib::addr()!=&lib::State::first || lib::kaddr()!=&lib::State::k) return 1;
    if (lib::read()!=17 || lib::State::Nested::depth!=3) return 2;
    lib::State::remote=15;
    return lib::read()!=27 || lib::State::other.n!=6;
}
EOC
"$host" -c note.cpp -o note.o
for opt in -O0 -O3; do
    for f in store def call; do
        "$host" -std=c++23 -fmodules-ts -fPIC "$opt" -c "$f.cpp" -o "$f.g.o"
        build -fPIC "$opt" -c "$f.cpp" -o "$f.f.o"
    done
    for side in f g; do
        nm -g "store.$side.o" | grep -q ' u _ZGVN3libW5store5State6markerE$'
        nm -g "store.$side.o" | grep -q ' u _ZN3libW5store5State6Nested5depthE$'
        nm -g "def.$side.o" | grep -q ' B _ZN3libW5store5State6remoteE$'
        nm -g "def.$side.o" | grep -q ' U _ZN3libW5store5State5localE$'
        for impl in f g; do
            for user in f g; do
                "$host" "call.$user.o" "def.$impl.o" "store.$side.o" note.o -o run
                log=$(./run)
                test "$log" = '1,2,3,4,5,6,7,-6,-2,'
            done
        done
    done
done
cat > types.cpp <<'EOC'
export module types;
export struct Incomplete;
export enum class Color : int;
export struct C {
    static int a;
    int f();
};
EOC
build -c types.cpp -o types.o
cat > complete.cpp <<'EOC'
module types;
struct Incomplete { int n; };
enum class Color : int { none };
int C::a = 7;
int C::f(){return a;}
EOC
build -c complete.cpp -o complete.o
nm -g complete.o | grep -q ' D _ZNW5types1C1aE$'
reject() {
    message=$1
    shift
    printf '%s\n' "$@" >bad.cpp
    rc=0
    build -c bad.cpp -o bad.o >err 2>&1 || rc=$?
    test "$rc" -gt 0 && test "$rc" -lt 128 && grep -Eq "error:.*$message" err || { cat err; exit 1; }
}
reject 'different module' 'import types;' 'int C::a=3;'
reject 'different module' 'import types;' 'int C::f(){return 3;}'
reject 'different module' 'import types;' 'struct Incomplete { int n; };'
reject 'different module' 'import types;' 'struct C;'
reject 'different module' 'import types;' 'enum class Color : int { none };'
reject 'redefinition' 'module store;' 'int lib::State::first=1;'
reject 'redefinition' 'module store;' 'int lib::State::local=1;'
reject 'in-class initializer' 'export module bad;' 'export struct C{static int n=7;};'
reject 'in-class initializer' 'export module bad;' 'int f(); export struct C{static int n=f();};'
echo 'native module static member tests passed'
