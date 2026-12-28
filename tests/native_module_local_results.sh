#!/bin/sh
set -eu
export LC_ALL=C
c=$(realpath "$1")
host=${CXX:-g++}
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
cd "$d"
cat >api.h <<'EOF'
auto global_factory(int i){
    struct Item{int x; int value()const{return x;}};
    return Item{i};
}
EOF
cat >host.cpp <<'EOF'
module;
#include "api.h"
export module host;
export using ::global_factory;
namespace {
int n=0;
int next(){return ++n;}
}
export auto make(){
    struct A{int inc(){return next();} int read()const{return n;}};
    return A{};
}
export auto nested(int seed){
    n=seed;
    struct A{inline auto create()const{struct B{int update(int x){return n+=x;}};return B{};}};
    return A{};
}
export auto box(int seed){
    n=seed;
    struct A{int inc(){return next();}};
    struct Box{A value;};return Box{};
}
export auto thing(int i){
    {struct V{int read(){return n;}}; V{}.read();}
    struct V{int x;V(int i):x(i){}operator int()const{return n+x;}int read(){return x;}};
    return V{i};
}
export auto private_helper(int n){
    struct Hidden{int read(const int* p){return *p;}};
    return Hidden{}.read(&n);
}
export int get(){return n;}
EOF
cat >user.cpp <<'EOF'
import host;
int main(){
    auto a=make();
    if(a.inc()!=1 || a.inc()!=2 || a.read()!=2)return 1;
    if(nested(10).create().update(7)!=17)return 2;
    if(box(31).value.inc()!=32 || a.read()!=32)return 3;
    auto v=thing(10);
    if(v.read()!=10 || int(v)!=42 || get()!=32)return 4;
    if(global_factory(42).value()!=42 || private_helper(42)!=42)return 5;
}
EOF
for opt in -O0 -O3; do
    for unit in host user; do
        "$host" -std=c++23 -fmodules-ts -fPIC "$opt" -c "$unit.cpp" -o "$unit.g.o"
        "$c" -std=c++23 -fmodules -fPIC "$opt" -c "$unit.cpp" -o "$unit.f.o"
    done
    # The owner alone has access to the anonymous namespace. Include
    # the discriminator of the second V and the nested non-inline member.
    for side in g f; do
        nm -P -g "host.$side.o" | grep -q '^_ZZW4host5thingiENK1VcviE_0v T'
        nm -P -g "host.$side.o" | grep -q '^_ZZZW4host6nestediENK1A6createEvEN1B6updateEi T'
        nm -P -g "user.$side.o" | grep -q '^_ZZW4host4makevEN1A3incEv U'
        nm -P -g "user.$side.o" | grep -q '^_Z14global_factoryi U'
    done
    for provider in g f; do
        for user in g f; do
            "$host" -Wl,-z,text "host.$provider.o" "user.$user.o" -o run
            ./run
        done
    done
done
cat >bad.cpp <<'EOF'
export module bad;
export auto nontrivial(){struct Item{~Item(){}};return Item{};}
EOF
if "$c" -std=c++23 -fmodules -c bad.cpp -o bad.o 2>err; then exit 1; fi
grep -q 'unsupported exported C++ definition' err
echo 'native module local result member tests passed'
