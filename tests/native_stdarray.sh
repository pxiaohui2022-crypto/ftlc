#!/bin/sh
set -eu
c=$(realpath "$1")
host=${CXX:-g++}
modules=${MODULE_CXX:-$host}
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
cd "$d"
cat > decl.inc <<'EOF'
using Vec3 = std::array<double,3>;
using Pair = std::array<double,2>;
using Grid = std::array<Pair,2>;
using Matrix = std::array<double,144>;
using Output = std::array<double,78>;
using Bytes = std::array<unsigned char,7>;
using Indices = std::array<int,3>;
static_assert(sizeof(Vec3) == 24 && alignof(Vec3) == alignof(double));
static_assert(sizeof(Matrix) == 1152 && alignof(Matrix) == alignof(double));
static_assert(sizeof(Grid) == 32 && sizeof(Bytes) == 7 && sizeof(Indices) == 12);
Vec3 cross(const Vec3&, const Vec3&);
Pair fused(Pair, const Pair&, Pair);
Matrix adjust(Matrix, double);
Output fill(double, double, double, double);
Vec3& update(Vec3&, const Matrix&, const std::array<float,4>&);
const Pair* select(const Pair*, const Pair*);
Grid transpose(Grid);
Bytes patch(Bytes, const Bytes&);
Indices add(Indices, Indices);
EOF
cat > body.inc <<'EOF'
Vec3 cross(const Vec3& a, const Vec3& b) {
    return {a[1]*b[2]-a[2]*b[1], a[2]*b[0]-a[0]*b[2], a[0]*b[1]-a[1]*b[0]};
}
Pair fused(Pair a, const Pair& b, Pair c) { return {a[0]+b[0]*c[0], a[1]+b[1]*c[1]}; }
Matrix adjust(Matrix m, double inc) { m[0]+=inc; m[143]-=inc; return m; }
Output fill(double a, double b, double c, double d) {
    Output x{};
    x[3] = a+b+c+d;
    return x;
}
Vec3& update(Vec3& out, const Matrix& m, const std::array<float,4>& f) {
    out[0] += m[143]+f[3];
    return out;
}
const Pair* select(const Pair* a, const Pair* b) { return (*a)[0] > (*b)[0] ? a : b; }
Grid transpose(Grid g) { return {Pair{g[0][0],g[1][0]}, Pair{g[0][1],g[1][1]}}; }
Bytes patch(Bytes a, const Bytes& b) { a[6]+=b[0]; return a; }
Indices add(Indices a, Indices b) { a[2]+=b[1]; return a; }
EOF
cat > check.inc <<'EOF'
int main() {
    using namespace linear::ops;
    Vec3 r = cross({1,2,3}, {4,5,6});
    if (r[0]!=-3 || r[1]!=6 || r[2]!=-3) return 1;
    Pair s = fused({2,3}, {4,5}, {6,7});
    if (s[0]!=26 || s[1]!=38) return 2;
    Matrix m{};
    m[143]=9;
    Matrix n = adjust(m, 2.5);
    if (n[0]!=2.5 || n[143]!=6.5 || m[143]!=9 || m[0]!=0) return 3;
    Output x = fill(1,2,3,4);
    if (x[3]!=10 || x[77]!=0) return 4;
    std::array<float,4> f{1,2,3,4};
    if (&update(r,n,f)!=&r || r[0]!=7.5) return 5;
    Pair t{27,43};
    if (select(&s,&t)!=&t) return 6;
    Grid h = transpose({s,t});
    if (h[0][0]!=26 || h[0][1]!=27 || h[1][0]!=38 || h[1][1]!=43) return 7;
    Bytes a{13,0,0,0,0,0,9};
    Bytes b = patch(a,a);
    if (b[6]!=22 || a[6]!=9) return 8;
    Indices i = add({1,2,3}, {4,5,6});
    if (i[0]!=1 || i[1]!=2 || i[2]!=8) return 9;
    return 0;
}
EOF
for mode in plain module; do
    if [ "$mode" = module ]; then
        cat >api.cpp <<'EOF'
module;
#include <array>
export module math.vec;
export namespace linear::ops {
#include "decl.inc"
#include "body.inc"
}
EOF
        printf '#include <array>\nimport math.vec;\n#include "check.inc"\n' >client.cpp
        set -- -fmodules-ts
        compiler=$modules
        flags=-fmodules
    else
        printf '#include <array>\nnamespace linear::ops {\n#include "decl.inc"\n}\n' >api.h
        printf '#include "api.h"\nnamespace linear::ops {\n#include "body.inc"\n}\n' >api.cpp
        printf '#include "api.h"\n#include "check.inc"\n' >client.cpp
        set --
        compiler=$host
        flags=-fnative-cxx
    fi
    for opt in -O0 -O3; do
        for src in api client; do
            "$compiler" -std=c++23 "$@" "$opt" -fPIC -c "$src.cpp" -o "$src.g.o"
            "$c" --native-link "$flags" -std=c++23 "$opt" -c "$src.cpp" -o "$src.f.o"
        done
        for lib in g f; do
            nm -g -P --defined-only "api.$lib.o" | awk '$2=="T" {print $1}' | sort >"$lib.nm"
            for caller in g f; do
                "$compiler" "api.$lib.o" "client.$caller.o" -o run
                ./run
            done
        done
        diff -u g.nm f.nm
    done
done
# An ordinary template named array must retain its own identity. Link three
# overloads to check the names as well as the independent layouts.
cat >distinct.h <<'EOF'
#include <array>
namespace fake { template<class T, unsigned long N> struct array { T __a[N]; }; }
template<class T, unsigned long N> struct array { T data[N]; };
int pick(fake::array<double,3>);
int pick(std::array<double,3>);
int pick(const array<double,3>&);
EOF
cat >distinct.cpp <<'EOF'
#include "distinct.h"
int pick(fake::array<double,3> a){return int(a.__a[0]);}
int pick(std::array<double,3> a){return int(a[1]);}
int pick(const array<double,3>& a){return int(a.data[2]);}
EOF
cat >unique.cpp <<'EOF'
#include "distinct.h"
int main(){
    fake::array<double,3> x{{3,7,9}};
    std::array<double,3> y{{3,7,9}};
    array<double,3> z{{3,7,9}};
    return pick(x)!=3 || pick(y)!=7 || pick(z)!=9;
}
EOF
for unit in distinct unique; do
    "$host" -std=c++23 -c "$unit.cpp" -o "$unit.g.o"
    "$c" --native-link -fnative-cxx -std=c++23 -c "$unit.cpp" -o "$unit.f.o"
done
for side in f g; do
    nm -g -P --defined-only "distinct.$side.o" | awk '$2=="T"{print $1}' | sort >"$side.nm"
done
test "$(wc -l <g.nm)" -eq 3
cmp g.nm f.nm
"$host" distinct.f.o unique.g.o -o run
./run
"$host" distinct.g.o unique.f.o -o run
./run
for code in 'int bad(std::array<double,0> a){ return int(a.size()); }' \
            'struct X { int n; ~X(); }; int bad(std::array<X,3> a) { return a[0].n; }' \
            'struct alignas(32) X { int n; }; int bad(const std::array<X,3>& a) { return a[0].n; }' \
            'namespace fake { template<class T, unsigned long N> struct array { T __a[N]; ~array(){} }; }
             int bad(fake::array<double,3> a) { return int(a.__a[0]); }' \
            'template<class T, unsigned long N> struct array { T data[N]; int flags:1; };
             int bad(const array<double,3>& a) { return int(a.data[0]); }'; do
    printf '#include <array>\n%s\n' "$code" > bad.cpp
    if "$c" --native-link -fnative-cxx -std=c++23 -c bad.cpp -o bad.o 2>err; then exit 1; fi
    grep -q 'unsupported exported C++ definition' err
done
echo 'native std::array ABI tests passed'
