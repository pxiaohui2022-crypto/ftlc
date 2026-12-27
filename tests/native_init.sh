#!/bin/sh
set -eu
c=$(realpath "$1")
cxx=${CXX:-g++}
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
cd "$d"
cat > record.cpp <<'EOF'
#include <cstdio>
extern "C" int record(int i) { std::printf("%d,", i); return i; }
EOF
cat > first.cpp <<'EOF'
extern "C" int record(int);
struct Marker {
    int n;
    Marker(int value) : n(value) { record(n); }
    ~Marker() { record(-n); }
};
static Marker a(1), b(2);
extern "C" int sum() { return a.n+b.n; }
EOF
cat > second.cpp <<'EOF'
extern "C" int record(int);
static const int unused = record(3);
struct Last {
    Last() { record(4); }
    ~Last() { record(-4); }
};
static Last last;
EOF
cat > const.cpp <<'EOF'
extern "C" int record(int);
struct A { int n; ~A() { n += 2; record(-n); } };
const A a{1};
struct B {
    int n;
    constexpr B(int i) : n(i) {}
    ~B() { record(-n); }
};
static constinit const B b(2);
extern "C" int sum() { return a.n+b.n; }
EOF
cat > main.cpp <<'EOF'
extern "C" int record(int);
extern "C" int sum();
static int x = record(5);
int main() { record(6); return x!=5 || sum()!=3; }
EOF
cat > loader.cpp <<'EOF'
#include <dlfcn.h>
extern "C" int record(int);
int main() {
    for (int i=0;i<2;++i) {
        void* p = dlopen("./libtest.so", RTLD_NOW);
        if (!p || dlopen("./libtest.so", RTLD_NOW)!=p) return 1;
        auto sum = reinterpret_cast<int(*)()>(dlsym(p,"sum"));
        if (!sum || sum()!=3 || dlclose(p)) return 2;
        record(7);
        if (dlclose(p)) return 3;
        record(8);
    }
}
EOF
"$cxx" -fPIC -c record.cpp -o record.o
"$cxx" loader.cpp record.o -rdynamic -ldl -o loader
for opt in -O0 -O3; do
    for unit in first second main; do
        "$c" --native-object "$opt" -fPIC -c "$unit.cpp" -o "$unit.o"
        readelf -SW "$unit.o" | grep -q '\.init_array .*INIT_ARRAY'
        readelf -rW "$unit.o" | grep -q '\.rela.init_array'
        if nm -g "$unit.o" | grep -q '__ftl_'; then exit 1; fi
        "$cxx" "$opt" -fPIC -c "$unit.cpp" -o "host-$unit.o"
    done
    for units in 'first.o second.o main.o' 'host-first.o second.o main.o' \
                 'first.o host-second.o host-main.o' 'host-first.o host-second.o host-main.o'; do
        "$cxx" -Wl,--gc-sections,-z,text $units record.o -o check
        test "$(./check)" = '1,2,3,4,5,6,-4,-2,-1,'
    done
    "$c" --native-link "$opt" second.cpp first.cpp main.cpp record.o -o check
    test "$(./check)" = '3,4,1,2,5,6,-2,-1,-4,'
    "$c" --native-link -shared -Wl,--gc-sections,-z,text first.o second.o -o libtest.so
    pass='1,2,3,4,7,-4,-2,-1,8,'
    test "$(./loader)" = "$pass$pass"
    "$c" --native-link -std=c++20 "$opt" -shared -Wl,-z,text const.cpp -o libtest.so
    pass='7,-2,-3,8,'
    test "$(./loader)" = "$pass$pass"
done
echo 'extern "C" int simple(){ return 7; }' > plain.cpp
"$c" --native-object -c plain.cpp -o plain.o
if readelf -SW plain.o | grep -q '\.init_array'; then exit 1; fi
for decl in 'inline const int n = record(1);' \
            'struct S { inline static const int n = record(1); }; int f(){return S::n;}' \
            'template<int I> struct S { inline static const int n=record(I); }; int f(){return S<1>::n;}' \
            'template<int I> inline const int n = record(I); int f(){return n<1>;}' \
            '__attribute__((destructor)) static void cleanup(){record(-1);}' \
            'struct S { S(){record(1);} }; S x __attribute__((init_priority(200)));'; do
    printf 'extern "C" int record(int); %s\n' "$decl" > bad.cpp
    if "$c" --native-object -c bad.cpp -o bad.o 2>err; then exit 1; fi
    grep -Eq 'error: .*(inline|priority|static members|variable templates|function attributes)' err
done
echo 'native initializer tests passed'
