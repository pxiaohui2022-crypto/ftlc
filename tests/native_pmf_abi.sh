#!/bin/sh
# Exercise the same two-word member pointer across ordinary object files
# and independently compiled module units, in both compiler directions.
set -eu
export LC_ALL=C
c=$(realpath "$1")
host=${CXX:-g++}
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
cd "$d"
cat >types.h <<'EOF'
struct A {int a;};
struct B {
    int b;
    int add(int i)const{return b+i;}
    int mul(int i)const{return b*i;}
};
struct D:A,B {int c; int sum(int i)const{return a+b+c+i;}};
using P=int(D::*)(int)const;
using Q=int(B::*)(int)const;
P get(int);
P convert(Q);
int call(D*,P,int);
int spill(int,int,int,int,int,P,D*);
EOF
cat >impl.inc <<'EOF'
P get(int i){if(i)return &B::add;return &B::mul;}
P convert(Q q){return q;}
int call(D* d,P p,int i){return (d->*p)(i);}
int spill(int a,int b,int c,int x,int y,P p,D* d){return (d->*p)(a+b+c+x+y);}
EOF
cat >main.inc <<'EOF'
int main(int argc,char**){
    static_assert(sizeof(P)==16);
    D d{{32},{7},2};
    P f=get(1), g=get(0);
    if((d.*f)(5)!=12 || (d.*g)(5)!=35)return 1;
    if(call(&d,&B::add,4)!=11 || call(&d,&B::mul,4)!=28)return 2;
    if((d.*convert(&B::add))(3)!=10)return 3;
    if(f!=&B::add || g!=&B::mul || f==g || convert(nullptr)!=nullptr || !g)return 4;
    if(spill(1,2,3,4,5,&B::mul,&d)!=105)return 5;
    P a=argc==1?&B::add:&B::mul;
    if((d.*a)(4)!=(argc==1?11:28))return 6;
    P p[]={&B::add,&B::mul,nullptr};
    if(p[0]!=f || p[1]!=g || p[2])return 7;
    p[1]=nullptr;
    if(p[1]!=nullptr)return 8;
    if(call(&d,&D::sum,1)!=42)return 10;
    return 0;
}
EOF
cat >lib.cpp <<'EOF'
#include "types.h"
#include "impl.inc"
P table[]={&B::add,&B::mul,nullptr};
EOF
cat >user.cpp <<'EOF'
#include "types.h"
extern P table[];
int check(){
    return table[0]!=&B::add || table[1]!=&B::mul || table[2]!=nullptr;
}
EOF
sed '/^int main/a\    if(check())return 9;' main.inc >>user.cpp
{ echo 'export module pm;'; echo 'export {'; cat types.h; echo '}'; } >pm.cpp
{ echo 'module pm;'; cat impl.inc; } >impl.cpp
{ echo 'import pm;'; cat main.inc; } >client.cpp
for opt in -O0 -O3; do
    for unit in lib user; do
        "$host" -std=c++23 -fPIC "$opt" -c "$unit.cpp" -o "$unit.g.o"
        "$c" -std=c++23 --native-link -fnative-cxx -fPIC "$opt" -c "$unit.cpp" -o "$unit.f.o"
    done
    for unit in pm impl client; do
        "$host" -std=c++23 -fmodules-ts -fPIC "$opt" -c "$unit.cpp" -o "$unit.g.o"
        "$c" -std=c++23 -fmodules -fPIC "$opt" -c "$unit.cpp" -o "$unit.f.o"
    done
    for unit in lib impl; do
        for side in g f; do
            nm -P -g "$unit.$side.o" | awk '$2=="T" && $1~/^_Z[W0-9]/{print $1}' | sort >"$side.names"
        done
        cmp g.names f.names
        test "$(wc -l <f.names)" -eq 4
    done
    for a in g f; do
        for b in g f; do
            "$host" -Wl,-z,text "lib.$a.o" "user.$b.o" -o run
            ./run
            ./run arg
            for owner in g f; do
                "$host" -Wl,-z,text "pm.$owner.o" "impl.$a.o" "client.$b.o" -o run
                ./run
                ./run arg
            done
        done
    done
done
echo 'native member function pointer ABI tests passed'
