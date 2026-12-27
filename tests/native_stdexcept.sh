#!/bin/sh
set -eu
c=$(realpath "$1")
host=${CXX:-g++}
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
cd "$d"
cat >library.cpp <<'EOF'
#include <stdexcept>
extern "C" void record(int id);
struct Guard { int id; ~Guard() { record(id); } };
void no_guard() { throw std::runtime_error("plain"); }
EOF
cat >main.cpp <<'EOF'
#include <cstring>
#include <stdexcept>
#include <typeinfo>
int trace;
extern "C" void record(int id) { trace=10*trace+id+4*std::uncaught_exceptions(); }
void no_guard();
int main() {
    try { no_guard(); return 1; }
    catch (const std::runtime_error& e) { if (std::strcmp(e.what(),"plain")) return 2; }
EOF
for type in logic_error domain_error invalid_argument length_error out_of_range \
            runtime_error range_error overflow_error underflow_error; do
    cat >>library.cpp <<EOF
void emit_$type(const char* msg) {
    Guard a{1};
    if (msg) { Guard b{2}; throw std::$type(msg); }
    throw std::$type{"literal"};
}
EOF
    cat >>main.cpp <<EOF
    extern void emit_$type(const char*);
    for (int i=0;i<2;++i) {
        trace=0;
        try { emit_$type(i ? "pointer" : nullptr); return 3; }
        catch (const std::$type& e) {
            if (typeid(e)!=typeid(std::$type)||std::strcmp(e.what(),i ? "pointer" : "literal")) return 4;
            if (trace!=(i ? 65 : 5)) return 5;
        }
    }
EOF
done
echo '}' >>main.cpp
for opt in -O0 -O3; do
    "$c" --native-link -fnative-cxx "$opt" -c library.cpp -o library.o
    "$host" -shared -Wl,-z,text,--fatal-warnings library.o -o libthrow.so
    "$host" -std=c++20 "$opt" main.cpp -L. -lthrow '-Wl,-rpath,$ORIGIN' -o test
    ./test
done
for bad in 'void f() noexcept { throw std::runtime_error("x"); }' \
           'void f(int x) { throw std::logic_error(x); }' \
           'namespace other { struct logic_error { const char* s; }; } void f() { throw other::logic_error{"x"}; }'; do
    printf '#include <stdexcept>\n%s\n' "$bad" >bad.cpp
    if "$c" --native-link -fnative-cxx -c bad.cpp -o bad.o 2>err; then exit 1; fi
    grep -Eq 'unsupported exception type|inside noexcept|narrow character message' err
done
echo 'native standard exceptions passed'
