#!/bin/sh
set -eu
c=$(realpath "$1")
host=${CXX:-g++}
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
cd "$d"
cat > library.cpp <<'EOF'
int external(int);
extern "C" void record(int);
struct Guard { int id; ~Guard() { record(id); } };
enum class Mode : unsigned char { fallback=7, active=205 };
int pick(int n) noexcept {
    return int([n]() noexcept -> Mode {
        Guard outer{1};
        try {
            Guard inner{2};
            if (external(n)) return Mode::active;
        } catch(...) { Guard handled{3}; }
        return Mode::fallback;
    }());
}
int local(int n) noexcept {
    try { if(n<0) throw n; return n; } catch(...) { return 91; }
}
int constant() {
    static const int n=[]() noexcept {
        try {return 5;} catch(...) {}
        return 6;
    }();
    return n;
}
int escaping(int n) noexcept {
    if(n==1) external(-1);
    try { if(n==2 || n==3) return external(-n); }
    catch(...) {
        if(n==2) return external(-4);
        throw;
    }
    return external(-5);
}
// The host can detect a spurious exception crossing the noexcept frame.
int enter(int n) {return escaping(n);}
EOF
cat > host.cpp <<'EOF'
#include <exception>
#include <cstdlib>
int pick(int) noexcept, local(int) noexcept;
int constant(), enter(int);
int trace, expected;
extern "C" void record(int n){trace=trace*10+n+4*std::uncaught_exceptions();}
int external(int n){if(n<0) throw n; return n;}
int main(int argc, char** argv) {
    if(argc==1) {
        if(pick(0)!=7 || trace!=21) return 1;
        trace=0;
        if(pick(1)!=205 || trace!=21) return 2;
        trace=0;
        if(pick(-1)!=7 || trace!=631) return 3;
        if(local(6)!=6 || local(-1)!=91 || constant()!=5) return 4;
        return std::uncaught_exceptions()!=0;
    }
    int mode=argv[1][0]-'0';
    expected=mode==1?-1:mode==2?-4:mode==3?-3:-5;
    std::set_terminate([]{
        if(!std::current_exception()) std::_Exit(5);
        try {throw;} catch(int n){std::_Exit(n==expected?0:6);} catch(...){std::_Exit(7);}
    });
    try {enter(mode); return 8;} catch(...){return 9;}
}
EOF
for opt in -O0 -O3; do
    "$host" -std=c++20 "$opt" -Wno-terminate library.cpp host.cpp -o reference
    "$c" --native-link -fnative-cxx "$opt" -c library.cpp -o library.o
    "$host" -shared -Wl,-z,text,--fatal-warnings library.o -o libhandlers.so
    "$host" -std=c++20 "$opt" host.cpp -L. -lhandlers '-Wl,-rpath,$ORIGIN' -o test
    for exe in ./reference ./test; do
        "$exe"
        for mode in 1 2 3 4; do "$exe" "$mode"; done
    done
done
echo 'void bad() noexcept {try {throw 1;} catch(int) {}}' >bad.cpp
if "$c" --native-link -fnative-cxx -c bad.cpp -o bad.o 2>err; then exit 1; fi
grep -q 'noexcept try requires catch' err
echo 'native noexcept catch tests passed'
