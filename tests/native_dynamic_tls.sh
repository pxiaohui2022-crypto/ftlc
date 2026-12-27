#!/bin/sh
# GNU TLS initialization ABI and per-thread destruction on glibc.
set -eu
ulimit -c 0
export LC_ALL=C
c=$(realpath "$1")
host=${CXX:-g++}
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
cd "$d"
cat >common.hpp <<'EOF'
extern "C" int mark(int) noexcept;
namespace ns {
struct Event {
    int id;
    Event(int i) noexcept : id(mark(i)) {}
    ~Event() noexcept {mark(-id);}
};
struct Fixed {int id; ~Fixed() noexcept {mark(-id);}};
struct Declared {int id; Declared() noexcept : id(12) {}};
struct Partial;
}
extern "C" void* partial_address();
EOF
cat >owner.cpp <<'EOF'
#include "common.hpp"
namespace ns {
thread_local int first=mark(1);
thread_local Event obj{2};
thread_local int next=mark(first+2);
thread_local Event other{4};
thread_local int constant=5;
}
thread_local int plain=mark(7);
extern "C" int* address(){return &ns::first;}
EOF
cat >fixed.cpp <<'EOF'
#include "common.hpp"
namespace ns {
constinit thread_local Fixed fixed{6};
constinit thread_local int ready=10;
thread_local Declared declared;
struct Partial {int id;};
thread_local Partial partial{42};
}
extern "C" void* partial_address(){return &ns::partial;}
EOF
cat >user.cpp <<'EOF'
#include "common.hpp"
namespace ns {
extern thread_local int first, next, constant;
extern thread_local Event obj;
extern constinit thread_local Fixed fixed;
extern constinit thread_local int ready;
extern thread_local Declared declared;
extern thread_local Partial partial;
}
extern "C" int* address();
extern "C" int* step(int round){
    extern thread_local int plain;
    if(ns::next!=3 || ns::obj.id!=2 || plain!=7) return nullptr;
    if(&ns::first!=address() || ns::first!=1+round || ns::constant!=5+round) return nullptr;
    if(ns::fixed.id!=6 || ns::ready!=10) return nullptr;
    if(ns::declared.id!=12 || &ns::partial!=partial_address()) return nullptr;
    thread_local int local=mark(8);
    thread_local ns::Event final_event{9};
    if(local!=8+round || final_event.id!=9)return nullptr;
    ++local;
    ++ns::first;
    ++ns::constant;
    return &ns::first;
}
extern "C" int attempt();
extern "C" int retry(){thread_local int n=attempt();return ++n;}
EOF
cat >host.cpp <<'EOF'
#include <cassert>
#include <dlfcn.h>
#include <pthread.h>
constexpr int n=4;
thread_local int current=-1;
int records[n][20], counts[n];
extern "C" int mark(int i) noexcept {
    assert(current>=0 && counts[current]<20);
    records[current][counts[current]++]=i;
    return i;
}
extern "C" int attempt(){thread_local int k;if(!k++)throw 42;return 12;}
#ifdef LATE
int* (*step)(int);
int (*retry)();
#else
extern "C" int* step(int);
extern "C" int retry();
#endif
int* values[n];
pthread_barrier_t barrier;
void* worker(void* arg){
    current=*(int*)arg;
    pthread_barrier_wait(&barrier);
    pthread_barrier_wait(&barrier);
    int* p=values[current]=step(0);
    assert(p && *p==2);
    pthread_barrier_wait(&barrier);
    for(int j=0;j<n;++j)if(j!=current)assert(p!=values[j]);
    for(int j=1;j<50;++j)assert(step(j)==p && *p==2+j);
    try { retry(); assert(false); } catch(int x){assert(x==42);}
    assert(retry()==13 && retry()==14);
    pthread_barrier_wait(&barrier);
    return nullptr;
}
int main(){
    int ids[]={0,1,2,3};
    pthread_t t[n];
    assert(!pthread_barrier_init(&barrier,nullptr,n+1));
    for(int i:ids)assert(!pthread_create(t+i,nullptr,worker,ids+i));
    pthread_barrier_wait(&barrier);
#ifdef LATE
    void* so=dlopen("./user.so", RTLD_LOCAL|RTLD_NOW);
    assert(so);
    step=(decltype(step))dlsym(so,"step");
    retry=(decltype(retry))dlsym(so,"retry");
    assert(step && retry);
#endif
    for(int i=0;i<3;++i)pthread_barrier_wait(&barrier);
    for(int i:ids){
        assert(!pthread_join(t[i],nullptr));
        int expected[]={1,2,3,4,7,8,9,-9,-6,-4,-2};
        assert(counts[i]==11);
        for(int j=0;j<11;++j)assert(records[i][j]==expected[j]);
    }
#ifdef LATE
    assert(!dlclose(so));
#endif
}
EOF
"$host" -pthread -c host.cpp -o host.o
"$host" -pthread -DLATE -rdynamic host.cpp -ldl -o late
for opt in -O0 -O3; do
    for f in owner fixed user; do
        "$host" -std=c++20 -fPIC "$opt" -c "$f.cpp" -o "$f.g.o"
        "$c" --native-link -fnative-cxx -std=c++20 -fPIC "$opt" -c "$f.cpp" -o "$f.f.o"
    done
    for a in g f; do
        nm -g "owner.$a.o" | awk '$2=="T" && $3~/^_ZTH/{n++;seen[$1]=1} END{exit n!=5 || length(seen)!=1}'
        nm -g "user.$a.o" | grep -q ' w _ZTHN2ns8constantE$'
        nm -g "user.$a.o" | grep -q ' U _ZTHN2ns5fixedE$'
        nm -g "fixed.$a.o" | grep -q ' T _ZTHN2ns8declaredE$'
        nm -g "user.$a.o" | grep -q ' w _ZTHN2ns7partialE$'
        if nm -g "user.$a.o" | grep -q '_ZTHN2ns5readyE$'; then exit 1; fi
        readelf -rW "user.$a.o" | grep -q 'GOTPCREL.*_ZTHN2ns8constantE'
        "$host" -shared -Wl,-z,text "owner.$a.o" "fixed.$a.o" -o libowner.so
        for b in g f; do
            "$host" -pthread -rdynamic host.o "owner.$a.o" "fixed.$a.o" "user.$b.o" -o direct
            ./direct
            "$host" -shared -Wl,-z,text "user.$b.o" -L. -lowner '-Wl,-rpath,$ORIGIN' -o user.so
            ./late
        done
    done
done
echo 'native dynamic TLS tests passed'
