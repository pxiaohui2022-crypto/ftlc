#!/bin/sh
set -eu
c=$(realpath "$1")
host=${CXX:-g++}
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
cd "$d"
cat >library.cpp <<'EOF'
#include <stdexcept>
int external(int);
extern "C" int inspect(const char*);
extern "C" void observe(int);
struct Guard { int id; ~Guard() { observe(id); } };
int basic(int n) {
    Guard outer{1};
    try { Guard inner{2}; return external(n); }
    catch (const std::exception& e) { Guard last{3}; return inspect(e.what()); }
}
int logic(int n) {
    try { return external(n); }
    catch (std::logic_error const& e) { return inspect(e.what()); }
}
int propagate(int n) {
    try { return external(n); }
    catch (std::exception& e) { observe(inspect(e.what())); throw; }
}
int local() {
    try { throw std::invalid_argument("local"); }
    catch (const std::logic_error& e) { return inspect(e.what()); }
}
int two(int n) {
    int a=0;
    try { a=external(n); } catch(const std::logic_error&) { a=1; }
    try { return external(-1); } catch(const std::runtime_error& e) { return a+inspect(e.what()); }
}
EOF
cat >main.cpp <<'EOF'
#include <stdexcept>
#include <cstring>
int basic(int), logic(int), propagate(int), local(), two(int);
int trace, destroyed, calls;
extern "C" void observe(int n) { trace=10*trace+n+4*std::uncaught_exceptions(); }
extern "C" int inspect(const char* s) {
    if (!std::strcmp(s,"overridden")) return 4;
    if (!std::strcmp(s,"runtime")) return 5;
    if (!std::strcmp(s,"local")) return 6;
    if (!std::strcmp(s,"domain")) return 7;
    return -1;
}
struct First {
    virtual ~First()=default;
    virtual const char* different() const {return "wrong base";}
    int marker=91;
};
struct Derived final : First, std::logic_error {
    Derived(): std::logic_error("wrong dispatch") {}
    ~Derived() { ++destroyed; }
    const char* what() const noexcept override {
        ++calls;
        return marker==91 ? "overridden" : "wrong this";
    }
};
int external(int n) {
    if(n==-1) throw std::runtime_error("runtime");
    if(n==-2) throw Derived{};
    if(n==-3) throw std::domain_error("domain");
    if(n==-4) throw 42;
    return n;
}
int main() {
    if(basic(44)!=44 || trace!=21) return 1;
    trace=0;
    if(basic(-2)!=4 || trace!=631 || destroyed!=1 || calls!=1) return 2;
    if(logic(-2)!=4 || destroyed!=2 || calls!=2) return 3;
    if(logic(-3)!=7 || basic(-1)!=5 || local()!=6 || two(-3)!=6) return 4;
    try { logic(-1); return 5; }
    catch(const std::runtime_error& e) {if(inspect(e.what())!=5) return 6;}
    trace=0;
    try { basic(-4); return 7; } catch(int x) {if(x!=42 || trace!=65) return 8;}
    trace=0;
    try { propagate(-2); return 9; }
    catch(const Derived& e) {
        if(static_cast<const void*>(&e)==static_cast<const std::exception*>(&e)) return 10;
        if(trace!=4 || destroyed!=2 || calls!=3 || e.marker!=91) return 11;
    }
    if(destroyed!=3 || std::uncaught_exceptions()) return 12;
EOF
for type in logic_error domain_error invalid_argument length_error out_of_range \
            runtime_error range_error overflow_error underflow_error; do
    cat >>library.cpp <<EOF
int check_$type() {
    try { throw std::$type("local"); }
    catch (const std::$type& e) { return e.what()[0]; }
}
EOF
    echo "extern int check_$type(); if (check_$type()!='l') return 13;" >>main.cpp
done
echo '}' >>main.cpp
for opt in -O0 -O3; do
    "$host" -std=c++20 "$opt" library.cpp main.cpp -o reference
    ./reference
    "$c" --native-link -fnative-cxx "$opt" -c library.cpp -o library.o
    nm -u library.o | grep -q _ZTISt9exception
    nm -u library.o | grep -q _ZTISt11logic_error
    "$host" -shared -Wl,-z,text,--fatal-warnings library.o -o libhandlers.so
    "$host" -std=c++20 "$opt" main.cpp -L. -lhandlers '-Wl,-rpath,$ORIGIN' -o test
    ./test
done
for bad in '(std::exception e) {}' '(std::logic_error&& e) {}' \
           '(volatile std::exception& e) {}' '(std::exception* e) {}' \
           '(const other::logic_error& e) {}' '(const std::exception& e) {auto copy=e;}' \
           '(const std::logic_error& e) {auto p=&e;}' \
           '(const std::logic_error& e) {e.what(1);}'; do
    printf '#include <stdexcept>\nnamespace other {struct logic_error{};}\nvoid f(){try{throw 1;}catch%s}\n' "$bad" >bad.cpp
    if "$c" --native-link -fnative-cxx -c bad.cpp -o bad.o 2>err; then exit 1; fi
    grep -Eq 'unsupported native catch type|standard exception reference only supports' err
done
echo 'native standard exception catch tests passed'
