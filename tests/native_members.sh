#!/bin/sh
set -eu
c=$(realpath "$1")
host=${CXX:-g++}
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
cd "$d"
cat > sample.hpp <<'EOF'
namespace test::abi {
struct Sample {
    char kind;
    double weight;
    int count;
    short code;
    int plus(int x) const { return x+count; }
    int update(int);
    int update(int) const;
    int get() const noexcept;
    double sum(double, double, const double*, const double*, double&, double&) const;
    static int add(int, int);
    int step() &;
    int step() &&;
};
}
class Hidden {
    int n = 13;
public:
    void write(int);
    int read() const;
};
EOF
cat > library.cpp <<'EOF'
#include "sample.hpp"
namespace test::abi {
int Sample::update(int x) { ++kind; count += x; code += 4; return count; }
int Sample::update(int x) const { return plus(x) + kind + code; }
int Sample::get() const noexcept { return count; }
double Sample::sum(double a, double b, const double* x, const double* y, double& t, double& v) const {
    t = a*weight;
    v = b*count;
    return t + v + x[0] + y[0];
}
int Sample::add(int a, int b) { return a+b; }
int Sample::step() & { return ++count; }
int Sample::step() && { return count+2; }
}
void Hidden::write(int i) { n = i; }
int Hidden::read() const { return n; }
EOF
cat > main.cpp <<'EOF'
#include "sample.hpp"
int main() {
    test::abi::Sample s{2,2.5,4,7};
    const auto& v = s;
    if (v.get()!=4 || v.update(5)!=18 || s.update(3)!=7) return 1;
    if (v.get()!=7 || s.code!=11 || s.kind!=3 || s.weight!=2.5) return 2;
    double a=5, b=11, c=0, d=0;
    if (v.sum(2,3,&a,&b,c,d)!=42 || c!=5 || d!=21) return 3;
    if (s.step()!=8 || static_cast<test::abi::Sample&&>(s).step()!=10) return 4;
    if (test::abi::Sample::add(8,1)!=9) return 5;
    Hidden h;
    if (h.read()!=13) return 6;
    h.write(-92);
    if (h.read()!=-92) return 7;
    return 0;
}
EOF
for o in -O0 -O3; do
    for f in library main; do
        "$host" -std=c++23 -fPIC "$o" -c "$f.cpp" -o "$f.g.o"
        "$c" --native-link -fnative-cxx -std=c++23 "$o" -c "$f.cpp" -o "$f.f.o"
    done
    for t in g f; do
        nm -g --defined-only -P "library.$t.o" | awk '$2=="T"{print $1}' | sort >"$t.nm"
        "$c" --native-link -shared -Wl,-z,defs,-z,text "library.$t.o" -o "lib$t.so"
    done
    cmp g.nm f.nm
    for t in g f; do
        for u in g f; do
            "$host" "main.$t.o" -L. "-l$u" '-Wl,-rpath,$ORIGIN' -o run
            ./run
        done
    done
done
for decl in 'struct A { virtual int get(); virtual int& ref(); };' 'struct Base { int x; }; struct A: virtual Base { int get(); };' \
            'struct A { unsigned x:3; int get(); };' 'struct A { int& x; int get(); };' \
            'struct __attribute__((packed)) A { char x; int y; int get(); };' \
            'struct alignas(32) A { int x; int get(); };'; do
    echo "$decl int A::get(){return 2;}" > bad.cpp
    if "$c" --native-link -fnative-cxx -c bad.cpp -o bad.o 2>err; then exit 1; fi
    grep -q 'unsupported exported C++ definition' err
done
# A private compiler-generated dispatch helper has no host ABI.
cat > closed.cpp <<'EOF'
struct Base {virtual int get() const = 0;};
struct Impl : Base {int get()const override { return 6; }};
struct More : Base {int get()const override { return 4; }};
extern "C" int read_it(int n){More b; Impl i;return (n ? static_cast<Base*>(&i) : &b)->get();}
EOF
cat > client.c <<'EOF'
int read_it(int);
int main(void) { return read_it(0)!=4 || read_it(1)!=6; }
EOF
for opt in -O0 -O3; do
    "$c" --native-link -fnative-cxx "$opt" -c closed.cpp -o closed.o
    if nm -g --defined-only closed.o | grep -q dispatch; then exit 1; fi
    cc -c client.c -o client.o
    "$host" client.o closed.o -o closed
    ./closed
done
echo 'native C++ member tests passed'
