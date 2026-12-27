#!/bin/sh
# Inline TLS variables share storage and a per-thread guard, even though
# each TU also owns independent TLS initialized by that same entry point.
set -eu
ulimit -c 0
export LC_ALL=C
c=$(realpath "$1")
host=${CXX:-g++}
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
cd "$d"
cat >unit.cpp <<'EOF'
extern "C" int record(int) noexcept;
struct Entry { int n; ~Entry() noexcept { record(-n); } };
namespace sample {
inline thread_local int first=record(1);
inline thread_local Entry fixed{2};
struct State {
    inline static thread_local int constant=3;
    inline static thread_local Entry last{record(4)};
};
}
inline thread_local int plain=record(5);
thread_local int OWN=record(6);
extern "C" void NAME(int** out) {
    out[0]=&sample::first;
    out[1]=&sample::State::constant;
    out[2]=&sample::fixed.n;
    out[3]=&sample::State::last.n;
    out[4]=&plain;
    out[5]=&OWN;
}
EOF
cat >host.cpp <<'EOF'
#include <cassert>
#include <dlfcn.h>
#include <pthread.h>
using Step=void(*)(int**);
extern "C" void left(int**),right(int**);
Step step[2];
thread_local int id;
int counts[4], logbook[4][24];
extern "C" int record(int x) noexcept {
    assert(counts[id]<24);
    logbook[id][counts[id]++]=x;
    return x;
}
void* worker(void* arg) {
    id=*(int*)arg;
    int *a[6], *b[6];
    step[id%2](a);
    int initial[]={1,3,2,4,5,6};
    for(int i=0;i<6;++i){assert(*a[i]==initial[i]); ++*a[i];}
    step[1-id%2](b);
    for(int i=0;i<5;++i)assert(a[i]==b[i] && *b[i]==initial[i]+1);
    assert(a[5]!=b[5] && *b[5]==6);
    return nullptr;
}
int main() {
#ifdef LATE
    void *l=dlopen("./left.so",RTLD_NOW|RTLD_LOCAL), *r=dlopen("./right.so",RTLD_NOW|RTLD_LOCAL);
    assert(l && r);
    step[0]=(Step)dlsym(l,"left"); step[1]=(Step)dlsym(r,"right");
    assert(step[0] && step[1]);
#else
    step[0]=left; step[1]=right;
#endif
    int ids[]={0,1,2,3};
    pthread_t threads[4];
    for(int i:ids)assert(!pthread_create(threads+i,nullptr,worker,ids+i));
    for(int i:ids){
        assert(!pthread_join(threads[i],nullptr));
        int expected[]={1,4,5,6,6,-5,-3};
        assert(counts[i]==7);
        for(int j=0;j<7;++j)assert(logbook[i][j]==expected[j]);
    }
#ifdef LATE
    dlclose(r); dlclose(l);
#endif
}
EOF
"$host" -pthread -c host.cpp -o host.o
"$host" -pthread -DLATE -rdynamic host.cpp -ldl -o late
for opt in -O0 -O3; do
    for side in left right; do
        "$host" "$opt" -std=c++20 -fPIC -DNAME="$side" -DOWN="own_$side" -c unit.cpp -o "$side.g.o"
        "$c" --native-link "$opt" -std=c++20 -fPIC -DNAME="$side" -DOWN="own_$side" -c unit.cpp -o "$side.f.o"
    done
    for abi in g f; do
        readelf -sW "left.$abi.o" | awk '($4=="TLS" && $5=="UNIQUE") || ($4=="FUNC" && $8~/^_ZTH/) {print $4,$5,$8}' | sort >"$abi.names"
    done
    test "$(grep -c 'FUNC WEAK' f.names)" -eq 4
    test "$(grep -c 'FUNC GLOBAL' f.names)" -eq 1
    cmp g.names f.names
    for a in g f; do
        for b in g f; do
            "$host" -pthread -rdynamic host.o "left.$a.o" "right.$b.o" -o direct
            ./direct
            "$host" -shared -Wl,-z,text "left.$a.o" -o left.so
            "$host" -shared -Wl,-z,text "right.$b.o" -o right.so
            ./late
        done
    done
done
reject() {
    printf '%s\n' "$1" >bad.cpp
    if "$c" --native-object -std=c++20 -c bad.cpp -o bad.o 2>err; then exit 1; fi
    grep -Eq 'TLS|non-inline static member' err
}
reject 'struct S { static inline thread_local int n; }; thread_local int S::n;'
reject 'struct S { static thread_local int n=3; };'
reject 'int f(); struct S { static inline thread_local int n=f(); };'
echo 'native inline TLS variable tests passed'
