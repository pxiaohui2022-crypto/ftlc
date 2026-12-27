#!/bin/sh
set -eu
c=$(realpath "$1")
host=${CXX:-g++}
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
cd "$d"
cat >api.hpp <<'EOF'
#include <array>
#include <span>
namespace model {
struct P { double x,y; };
struct Q { int n; double x; };
struct Result { double a,b,c; long id; };
struct V {
    std::array<double,2> a;
    P eval(P v) const;
    P sum(std::span<const double>) const;
    Q update(Q v, P add);
    Result expand(P v, Q q, long,long,long,long,long,long) const;
    static P identity(P v);
    static Result copy(Result r);
};
}
EOF
cat >func.cpp <<'EOF'
#include "api.hpp"
namespace model {
P V::eval(P v) const {return {a[0]*v.x,a[1]*v.y};}
P V::sum(std::span<const double> v) const {return {a[0]+v[0],a[1]+v[1]};}
Q V::update(Q v,P add){ a[0]+=add.x; a[1]+=add.y; return {v.n+1,v.x+a[0]}; }
Result V::expand(P v,Q q,long i,long j,long k,long l,long m,long n) const {
    return {a[0]*v.x,a[1]*v.y,q.x,q.n+i+2*j+3*k+4*l+5*m+6*n};
}
P V::identity(P v){return v;}
Result V::copy(Result r){return r;}
}
EOF
cat >main.cpp <<'EOF'
#include "api.hpp"
int main(){
    model::V v{{3.,4.}};
    auto p=v.eval({5.,6.});
    if(p.x!=15 || p.y!=24)return 1;
    double x[]={-3.,-1.};
    p=v.sum(std::span<const double>(x,2));
    if(p.x!=0 || p.y!=3)return 2;
    auto q=v.update({12,14.},{5.,6.});
    if(q.n!=13 || q.x!=22 || v.a[0]!=8 || v.a[1]!=10)return 3;
    auto r=v.expand({2.,5.},q,1,2,3,4,5,6);
    if(r.a!=16 || r.b!=50 || r.c!=22 || r.id!=104)return 4;
    r=model::V::copy(r);
    p=model::V::identity({45.,38.});
    if(r.a!=16 || r.b!=50 || r.c!=22 || r.id!=104 || p.x!=45 || p.y!=38)return 5;
}
EOF
for opt in -O0 -O3; do
    for name in func main; do
        "$host" -std=c++23 "$opt" -fPIC -c "$name.cpp" -o "$name.g.o"
        "$c" --native-link -fnative-cxx -std=c++23 "$opt" -c "$name.cpp" -o "$name.f.o"
    done
    for provider in f g; do
        "$host" -shared -Wl,-z,defs,-z,text "func.$provider.o" -o libv.so
        for client in g f; do
            "$host" "main.$client.o" -L. -lv '-Wl,-rpath,$ORIGIN' -o test
            ./test
        done
    done
done
echo 'native method aggregate tests passed'
