#!/bin/sh
# Check GNU C++ inline variables from both textual and header-unit users.
set -eu
export LC_ALL=C
c=$(realpath "$(command -v "$1")")
host=${CXX:-g++}
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
cd "$d"
cat > record.cpp <<'EOF'
#include <cstdio>
extern "C" int record(int v) noexcept { std::printf("%d,",v); return v; }
EOF
cat > api.hpp <<'EOF'
extern "C" int record(int) noexcept;
inline int count = 1;
namespace lib {
inline int value = record(2);
inline int data[2] = {3, 4};
inline int zero;
extern "C" { inline int external = record(9); }
inline constexpr int constant = 5;
struct Tracker {
    int n;
    ~Tracker() noexcept { record(-n); }
};
inline Tracker tracker{record(6)};
}
static inline int local = record(10);
EOF
cat > provider.cpp <<'EOF'
#include "api.hpp"
extern "C" int* at(int i) {
    if(i==0) return &count;
    if(i==1) return &lib::value;
    if(i==2) return &lib::data[1];
    if(i==3) return &lib::zero;
    if(i==5) return &lib::external;
    if(i==6) return &local;
    return &lib::tracker.n;
}
extern "C" const int* address() { return &lib::constant; }
EOF
cat > consumer.inc <<'EOF'
extern "C" int* at(int);
extern "C" const int* address();
int main(){
    if(at(0)!=&count || at(1)!=&lib::value || at(2)!=&lib::data[1]) return 1;
    if(at(3)!=&lib::zero || at(4)!=&lib::tracker.n || address()!=&lib::constant) return 2;
    if(count!=1 || lib::value!=2 || lib::data[1]!=4 || lib::zero!=0 || lib::tracker.n!=6) return 3;
    if(at(5)!=&lib::external || lib::external!=9 || at(6)==&local || *at(6)!=10 || local!=10) return 4;
    *at(0)+=41; *at(1)+=40; *at(2)+=38; *at(3)+=42; *at(4)=7;
    record(8);
    return count!=42 || lib::value!=42 || lib::data[1]!=42 || lib::zero!=42 || lib::tracker.n!=7;
}
EOF
echo '#include "api.hpp"
#include "consumer.inc"' > consumer.cpp
echo 'import "api.hpp";
#include "consumer.inc"' > imported.cpp
"$host" -fPIC -c record.cpp -o record.o
for opt in -O0 -O3; do
    for src in provider consumer; do
        "$host" -std=c++23 -fPIC "$opt" -c "$src.cpp" -o "$src.g.o"
        "$c" --native-link -fnative-cxx -std=c++23 -fPIC "$opt" -c "$src.cpp" -o "$src.f.o"
    done
    "$c" -std=c++23 -fmodules -fmodule-header -x c++-header api.hpp
    "$c" -std=c++23 -fmodules -fPIC "$opt" -c imported.cpp -o consumer.h.o
    for a in g f; do
        nm -g "provider.$a.o" | grep -q ' u _ZGVN3lib5valueE$'
        nm -g "provider.$a.o" | grep -q ' u _ZN3lib7trackerE$'
        nm -g "provider.$a.o" | grep -q ' u _ZGVN3lib8externalE$'
        for b in g f h; do
            "$host" "provider.$a.o" "consumer.$b.o" record.o -o run
            log=$(./run)
            test "$log" = '2,9,6,10,10,8,-7,'
            "$host" -shared -Wl,-z,defs,-z,text "provider.$a.o" record.o -o libstate.so
            "$host" "consumer.$b.o" -L. -lstate '-Wl,-rpath,$ORIGIN' -o run
            log=$(./run)
            test "$log" = '2,9,6,10,10,8,-7,'
        done
    done
done
echo 'inline int value; inline int value;' > bad.cpp
if "$c" --native-link -fnative-cxx -std=c++23 -c bad.cpp -o bad.o 2>err; then exit 1; fi
grep -q 'error:.*redefinition' err || { cat err; exit 1; }
echo 'native inline global data tests passed'
