#!/bin/sh
# SysV passes no data for an empty class, but the C++ expressions and
# the distinct identities of the arguments and result must be preserved.
set -eu
export LC_ALL=C
c=$(realpath "$1")
host=${CXX:-g++}
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
cd "$d"
cat >api.h <<'EOF'
struct E {};
struct Pair {long a;double b;};
struct Big {long a,b,c;};
E make(int,int*);
int run(E,int,int,E,int);
int distinct(E,E);
void touch(E);
Pair mix(E,Pair,E,double);
Big result(E,long,E,long);
EOF
cat >impl.inc <<'EOF'
E make(int i,int* count){*count+=i;return {};}
int run(E,int x,int y,E,int z){return 100*x+10*y+z;}
int distinct(E x,E y){return &x!=&y;}
void touch(E e){*reinterpret_cast<volatile unsigned char*>(&e)=42;}
Pair mix(E,Pair p,E,double y){return {p.a+1,p.b+y};}
Big result(E,long a,E,long b){return {a,b,a+b};}
EOF
cat >main.inc <<'EOF'
int main(){
    int count=0;
    E e=make(1,&count);
    if(run(make(2,&count),3,4,e,5)!=345 || count!=3)return 1;
    if(!distinct(e,e))return 2;
    touch(e);
    if(count!=3)return 6;
    Pair p=mix(e,{11,3.25},e,1.5);
    if(p.a!=12 || p.b!=4.75)return 4;
    Big b=result(e,13,e,29);
    if(b.a!=13 || b.b!=29 || b.c!=42)return 5;
}
EOF
{ echo '#include "api.h"'; cat impl.inc; } >lib.cpp
cat >>lib.cpp <<'EOF'
long spill(E,long a,long b,long c,long d,long e,long f,E,long g,Big x,E,long h){
    return a+b+c+d+e+f+g+h+x.a+x.b+x.c;
}
EOF
cat >user.cpp <<'EOF'
#include "api.h"
long spill(E,long,long,long,long,long,long,E,long,Big,E,long);
EOF
sed '/^    E e=/a\    if(spill(e,1,2,3,4,5,6,e,7,{8,9,10},e,11)!=66)return 3;' main.inc >>user.cpp
{ echo 'export module marker;'; echo 'export {'; cat api.h; echo '}'; } >marker.cpp
{ echo 'module marker;'; cat impl.inc; } >impl.cpp
{ echo 'import marker;'; cat main.inc; } >main.cpp
for opt in -O0 -O3; do
    for unit in lib user; do
        "$host" -std=c++23 -fPIC "$opt" -c "$unit.cpp" -o "$unit.g.o"
        "$c" -std=c++23 --native-link -fnative-cxx -fPIC "$opt" -c "$unit.cpp" -o "$unit.f.o"
    done
    for unit in marker impl main; do
        "$host" -std=c++23 -fmodules-ts -fPIC "$opt" -c "$unit.cpp" -o "$unit.g.o"
        "$c" -std=c++23 -fmodules -fPIC "$opt" -c "$unit.cpp" -o "$unit.f.o"
    done
    for a in g f; do
        for b in g f; do
            "$host" -Wl,-z,text "lib.$a.o" "user.$b.o" -o run
            ./run
            for owner in g f; do
                "$host" -Wl,-z,text "marker.$owner.o" "impl.$a.o" "main.$b.o" -o run
                ./run
            done
        done
    done
done
# GCC 16 uses different stack offsets in the defining and importing TUs
# when a stack argument follows a module-attached empty class.
cat >ambiguous.cpp <<'EOF'
export module ambiguous;
export struct E {};
export int f(E,int,int,int,int,int,int,int v){return v;}
EOF
if "$c" -std=c++23 -fmodules -c ambiguous.cpp -o bad.o 2>err; then exit 1; fi
grep -q 'ambiguous stack layout' err
for kind in 'struct E {~E(){}};' 'struct E {E(const E&);};' 'struct E {}; struct S{E e;double x;};'; do
    case "$kind" in
        *'struct S'*) ty=S ;;
        *) ty=E ;;
    esac
    echo "$kind int f($ty){return 1;}" >bad.cpp
    if "$c" -std=c++23 --native-link -fnative-cxx -c bad.cpp -o bad.o 2>err; then exit 1; fi
    grep -q 'unsupported exported C++ definition' err
done
echo 'native empty class tests passed'
