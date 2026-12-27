#!/bin/sh
# Each compiler builds its own interface. The implementation object owns
# the per-thread entry even when the first access occurs in the importer.
set -eu
export LC_ALL=C
c=$(realpath "$1")
host=${CXX:-g++}
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
cd "$d"
cat >store.cpp <<'EOF'
export module thread.lib;
extern "C" int event(int) noexcept;
export namespace lib {
thread_local int first=event(1);
inline thread_local int second=event(2);
struct A { int n; ~A() noexcept {event(-n);} };
inline thread_local A obj{event(3)};
struct S {
    inline static thread_local int count=event(4);
    static thread_local int outer;
};
thread_local int S::outer=event(5);
int* addr(){return &second;}
}
EOF
cat >user.cpp <<'EOF'
import thread.lib;
extern "C" int event(int) noexcept;
int main(){
    event(7);
    if(lib::first!=1 || lib::second!=2 || lib::addr()!=&lib::second) return 1;
    if(lib::obj.n!=3 || lib::S::count!=4 || lib::S::outer!=5)return 2;
    ++lib::S::count;
    lib::obj.n=9;
    return lib::S::count!=5;
}
EOF
cat >event.cpp <<'EOF'
#include <cstdio>
extern "C" int event(int i) noexcept {std::printf("%d,",i);return i;}
EOF
"$host" -c event.cpp -o event.o
for opt in -O0 -O3; do
    for unit in store user; do
        "$host" -std=c++23 -fmodules-ts -fPIC "$opt" -c "$unit.cpp" -o "$unit.g.o"
        "$c" -std=c++23 -fmodules -fPIC "$opt" -c "$unit.cpp" -o "$unit.f.o"
    done
    for a in g f; do
        nm -g "store.$a.o" | grep -q ' W _ZTHN3libW6threadW3lib1S5countE$'
        nm -g "store.$a.o" | grep -q ' T _ZTHN3libW6threadW3lib1S5outerE$'
        for b in g f; do
            "$host" "store.$a.o" "user.$b.o" event.o -o run
            log=$(./run)
            test "$log" = '7,1,2,3,4,5,-9,'
        done
    done
done
echo 'native module TLS tests passed'
