#!/bin/sh
# Compare module linkage with GCC, including C++ substitution indices.
set -eu
c=$(realpath "$1")
host=${CXX:-g++}
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
cd "$d"
cat > api.cpp <<'EOF'
export module WW.math.v1;
export int count = 2;
export const int factor = 3;
export int sum(int& a, int& b) { return a+b; }
export namespace math::detail {
    int count = 4;
    int sum(const int* a, const int* b) { return *a + *b + count; }
    struct Value {
        int n;
        int add(int&, int&) const;
        int bump(int x) { return n+x; }
        static int twice(int x) { return 2*x; }
        inline int local() const { return n; }
        constexpr int meaning() const { return 42; }
    };
    int Value::add(int& a, int& b) const { return n+a+b; }
}
export extern "C" int c_sum(int a, int b) { return a+b; }
export extern "C++" int square(int x) { return x*x; }
EOF
cat > client.cpp <<'EOF'
import WW.math.v1;
int main() {
    int a = 4, b = 5;
    if (sum(a,b)!=9 || c_sum(a,b)!=9 || square(a)!=16) return 1;
    if (count!=2 || factor!=3 || math::detail::count!=4) return 2;
    if (math::detail::sum(&a,&b)!=13) return 3;
    math::detail::count = 7;
    if (math::detail::sum(&a,&b)!=16 || count!=2) return 4;
    math::detail::Value v{33};
    if (v.add(a,b)!=42) return 5;
    if (v.bump(9)!=42 || v.twice(21)!=42 || v.local()!=33 || v.meaning()!=42) return 6;
}
EOF
for opt in -O0 -O3; do
    for f in api client; do
        "$host" -std=c++23 -fmodules-ts "$opt" -c "$f.cpp" -o "$f.g.o"
    done
    for f in api client; do
        "$c" --native-link -fmodules -std=c++23 "$opt" -c "$f.cpp" -o "$f.f.o"
    done
    for lib in g f; do
        nm -g -P --defined-only "api.$lib.o" | awk '{print $1}' | sort >"$lib.nm"
        for caller in g f; do
            "$host" "api.$lib.o" "client.$caller.o" -o run
            ./run
        done
    done
    diff -u g.nm f.nm
done
echo 'native C++ module ABI tests passed'
