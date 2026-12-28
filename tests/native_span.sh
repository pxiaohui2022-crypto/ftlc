#!/bin/sh
set -eu
c=$(realpath "$1")
host=${CXX:-g++}
modules=${MODULE_CXX:-$host}
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
cd "$d"
cat > decl.inc <<'EOF'
using Read = std::span<const double>;
using Write = std::span<int>;
static_assert(sizeof(Read)==16 && alignof(Read)==8);
static_assert(sizeof(Write)==16 && alignof(Write)==8);
double blend(double, Read, Read, double, double);
Write advance(Write, int);
const Read& longer(const Read&, const Read&);
long spilled(long,long,long,long,long, Read, long);
EOF
cat > body.inc <<'EOF'
double blend(double t, Read a, Read b, double x, double y) {
    return t*(a[0]+b[0])+a.size()+b.size()+x+y;
}
Write advance(Write out, int delta) {
    if (out.empty()) return out;
    out[0]+=delta;
    return out.subspan(1);
}
const Read& longer(const Read& a, const Read& b) { return a.size() > b.size() ? a : b; }
long spilled(long a, long b, long c, long d, long e, Read x, long f) {
    return a+b+c+d+e+(long)x.size()+(long)x[1]+f;
}
EOF
cat > check.inc <<'EOF'
int main() {
    using namespace num;
    double a[]={3,4,5}, b[]={2,6};
    Read r(a), s(b);
    struct Words { const double* p; unsigned long count; } bits{};
    static_assert(sizeof(Words)==sizeof(Read));
    __builtin_memcpy(&bits,&r,sizeof(bits));
    if (bits.p!=a || bits.count!=3) return 7;
    if (blend(2,r,s,7,8)!=30) return 1;
    if (&longer(s,r)!=&r) return 2;
    int values[]={3,5,7,9};
    Write w = advance(values,4);
    if (values[0]!=7 || w.size()!=3 || w.data()!=values+1) return 3;
    w[0]=13;
    if (values[1]!=13) return 4;
    Write empty = advance({},7);
    if (!empty.empty() || empty.data()!=nullptr) return 5;
    if (spilled(1,2,3,4,5,r,6)!=28) return 6;
    return 0;
}
EOF
for mode in plain module; do
    if [ "$mode" = module ]; then
        cat > api.cpp <<'EOF'
module;
#include <span>
export module num.core;
export namespace num {
#include "decl.inc"
#include "body.inc"
}
EOF
        printf '#include <span>\nimport num.core;\n#include "check.inc"\n' >client.cpp
        set -- -fmodules-ts
        compiler=$modules
        flags=-fmodules
    else
        printf '#include <span>\nnamespace num {\n#include "decl.inc"\n}\n' >api.h
        printf '#include "api.h"\nnamespace num {\n#include "body.inc"\n}\n' >api.cpp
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
# Ordinary pointer/length templates are not aliases of std::span.
cat >distinct.h <<'EOF'
#include <span>
namespace fake {
    template<class T, unsigned long N=(unsigned long)-1> struct span {T* p;long n;};
}
int pick(fake::span<int>);
int pick(std::span<int>);
EOF
cat >distinct.cpp <<'EOF'
#include "distinct.h"
int pick(fake::span<int> a){return *a.p;}
int pick(std::span<int> a){return a[1];}
EOF
cat >unique.cpp <<'EOF'
#include "distinct.h"
int main(){
    int data[]={3,7,9};
    fake::span<int> x{data,3};
    std::span<int> y(data,3);
    return pick(x)!=3 || pick(y)!=7;
}
EOF
for unit in distinct unique; do
    "$host" -std=c++23 -c "$unit.cpp" -o "$unit.g.o"
    "$c" --native-link -fnative-cxx -std=c++23 -c "$unit.cpp" -o "$unit.f.o"
done
for side in f g; do
    nm -g -P --defined-only "distinct.$side.o" | awk '$2=="T"{print $1}' | sort >"$side.nm"
done
test "$(wc -l <g.nm)" -eq 2
cmp g.nm f.nm
"$host" distinct.f.o unique.g.o -o run
./run
"$host" distinct.g.o unique.f.o -o run
./run
for code in 'int bad(std::span<int,3> a) { return a[0]; }' \
            'int bad(const std::span<int,0>& a) { return a.size(); }' \
            'struct X { int data; }; int bad(std::span<X> a) { return a[0].data; }' \
            'namespace fake { template<class T, unsigned long N = (unsigned long)-1>
             struct span { T* p; [[no_unique_address]] long n; }; } int bad(fake::span<int> a) { return *a.p; }' \
            'struct X { int* p; [[no_unique_address]] long n; }; int bad(X a) { return *a.p; }'; do
    printf '#include <span>\n%s\n' "$code" > bad.cpp
    if "$c" --native-link -fnative-cxx -std=c++23 -c bad.cpp -o bad.o 2>err; then exit 1; fi
    grep -q 'unsupported exported C++ definition' err
done
echo 'native std::span ABI tests passed'
