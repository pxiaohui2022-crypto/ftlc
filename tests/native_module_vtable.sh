#!/bin/sh
# Independently select a module interface, implementation, and caller.
# The caller must accept vtables and virtual PMFs built by either compiler.
set -eu
export LC_ALL=C
c=$(realpath "$1")
host=${CXX:-g++}
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
cd "$d"
cat >shape.cpp <<'EOF'
export module shape;
export namespace api {
struct Base {
    int x;
    Base(int v):x(v){}
    virtual int first(int v)const;
    virtual int second(int v=1)const {return x-v;}
    int plain(int v)const {return x*v;}
};
struct Derived:Base {
    int y;
    Derived(int v):Base(v),y(5){}
    int second(int v)const override;
    virtual int third()const {return x-y;}
};
using F=int(Base::*)(int)const;
F get(int);
int call(Base*,F,int);
int direct(Base*);
Derived& checked(Base&);
}
EOF
cat >impl.cpp <<'EOF'
module shape;
namespace api {
int Base::first(int v)const{return x+v;}
int Derived::second(int v)const{return x+y+v;}
F get(int n){if(!n)return &Base::first;if(n==1)return &Base::second;return &Base::plain;}
int call(Base* obj,F p,int v){return (obj->*p)(v);}
int direct(Base* obj){return obj->second();}
Derived& checked(Base& obj){return dynamic_cast<Derived&>(obj);}
}
EOF
cat >user.cpp <<'EOF'
#include <typeinfo>
import shape;
using namespace api;
int main(){
    Base b(37);
    Derived d(37);
    static_assert(sizeof(Base)==16 && sizeof(Derived)==16 && sizeof(F)==16);
    Base* ptr=&d;
    if(direct(&b)!=36 || direct(ptr)!=43 || ptr->second(8)!=50 || d.third()!=32)return 1;
    if(call(ptr,&Base::first,5)!=42 || call(ptr,&Base::second,7)!=49 || call(ptr,&Base::plain,2)!=74)return 2;
    if((ptr->*get(0))(5)!=42 || (ptr->*get(1))(7)!=49 || (ptr->*get(2))(2)!=74)return 3;
    if(dynamic_cast<Derived*>(&b) || dynamic_cast<Derived*>(ptr)!=&d)return 4;
    if(dynamic_cast<void*>(ptr)!=&d || dynamic_cast<Derived*>(static_cast<Base*>(nullptr)))return 5;
    if(typeid(*ptr)!=typeid(Derived) || typeid(b)==typeid(Derived))return 6;
    if(&checked(*ptr)!=&d)return 7;
}
EOF
cat >badcast.cpp <<'EOF'
#include <typeinfo>
import shape;
int main(){
    api::Base b(5);
    try {api::checked(b);}
    catch(const std::bad_cast&) {return 0;}
    return 1;
}
EOF
for opt in -O0 -O3; do
    for unit in shape impl user; do
        "$host" -std=c++23 -fmodules-ts -fPIC "$opt" -c "$unit.cpp" -o "$unit.g.o"
        "$c" -std=c++23 -fmodules -fPIC "$opt" -c "$unit.cpp" -o "$unit.f.o"
    done
    for side in g f; do
        nm -P -g "shape.$side.o" | awk '$1~/^_ZT[VIS]/ && $2=="V"{print $1,$4}' | sort >"$side.names"
    done
    test "$(wc -l <g.names)" -eq 6
    cmp g.names f.names
    "$host" -std=c++23 -fmodules-ts -fPIC "$opt" -c badcast.cpp -o badcast.o
    for a in g f; do
        "$host" -Wl,-z,text shape.f.o "impl.$a.o" badcast.o -o badcast
        ./badcast
        for b in g f; do
            for owner in g f; do
                "$host" -Wl,-z,text "shape.$owner.o" "impl.$a.o" "user.$b.o" -o run
                ./run
            done
        done
    done
done
cat >unsupported.cpp <<'EOF'
export module unsupported;
export struct Root {virtual int f(){return 1;}};
export struct Mixed:virtual Root {int f()override{return 2;}};
EOF
if "$c" -std=c++23 -fmodules -c unsupported.cpp -o bad.o 2>err; then exit 1; fi
grep -q 'unsupported derived virtual class layout' err
echo 'native module virtual dispatch tests passed'
