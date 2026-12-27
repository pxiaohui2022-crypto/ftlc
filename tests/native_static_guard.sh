#!/bin/sh
set -eu
c=$(realpath "$1")
host=${CXX:-g++}
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
cd "$d"
cat > library.cpp <<'EOF'
int initialize(int);
enum class Mode : unsigned char { fallback=7, active=205 };
int probe() noexcept {
    static const Mode value=[]() noexcept -> Mode {
        try { if(initialize(0)) return Mode::active; }
        catch(...) {}
        return Mode::fallback;
    }();
    return int(value);
}
int retry() {
    static const int value=initialize(1);
    return value;
}
int concurrent() {
    static const int value=initialize(2);
    return value;
}
EOF
cat > main.cpp <<'EOF'
#include <atomic>
#include <chrono>
#include <thread>
int probe() noexcept;
int retry(), concurrent();
std::atomic<int> calls[3]{};
int initialize(int n) {
    int i=++calls[n];
    if(!n || (n==1 && i==1)) throw 78;
    if(n==2) std::this_thread::sleep_for(std::chrono::milliseconds(15));
    return 40+i;
}
int main() {
    if(probe()!=7 || probe()!=7 || calls[0]!=1) return 1;
    try { retry(); return 2; } catch(int n) { if(n!=78) return 3; }
    if(retry()!=42 || retry()!=42 || calls[1]!=2) return 4;
    std::thread threads[8];
    std::atomic<int> done{0};
    for(auto& t:threads) t=std::thread([&]{if(concurrent()==41) ++done;});
    for(auto& t:threads) t.join();
    if(calls[2]!=1 || done!=8) return 5;
}
EOF
for opt in -O0 -O3; do
    "$c" --native-link -fnative-cxx "$opt" -c library.cpp -o library.o
    for fn in acquire release abort; do
        nm -u library.o | grep -q "__cxa_guard_$fn"
    done
    "$host" -shared -Wl,-z,text,--fatal-warnings library.o -o libguard.so
    "$host" -std=c++20 "$opt" -pthread main.cpp -L. -lguard '-Wl,-rpath,$ORIGIN' -o test
    timeout 10 ./test
done
cat > bad.cpp <<'EOF'
int initialize();
extern "C" void finalize();
struct E { int n; ~E(){finalize();} };
int read_value(){static E value{initialize()};return value.n;}
EOF
if "$c" --native-link -fnative-cxx -c bad.cpp -o bad.o 2>err; then exit 1; fi
grep -q 'static local requires native destructor registration' err
cat >single.hpp <<'SRC'
extern "C" int init();
inline int &shared_value() { static int value = init(); return value; }
SRC
cat >call.cpp <<'SRC'
#include "single.hpp"
extern "C" int *NAME() { return &shared_value(); }
SRC
cat >both.cpp <<'SRC'
extern "C" int *one(), *two();
extern int runs;
SRC
cat >provider.cpp <<'SRC'
int runs=0;
extern "C" int init(){return ++runs;}
SRC
cat >>both.cpp <<'SRC'
int main(){int* p = one(); int* q = two();return p!=q||*q!=1||runs!=1;}
SRC
"$host" -fPIC -c provider.cpp -o provider.o
"$host" -fPIC -c both.cpp -o main.o
for who in one two; do
  "$c" --native-link -fnative-cxx -std=c++23 -O3 -DNAME=$who -c call.cpp -o $who.f.o
  "$host" -fPIC -std=c++23 -O3 -DNAME=$who -c call.cpp -o $who.g.o
done
for x in g f; do for y in g f;do
  "$host" main.o provider.o one.$x.o two.$y.o -o both
  ./both
  "$host" -shared -Wl,-z,defs,-z,text one.$x.o two.$y.o provider.o -o libboth.so
  "$host" main.o -L. -lboth '-Wl,-rpath,$ORIGIN' -o both
  ./both
done; done
echo 'native static guard tests passed'
