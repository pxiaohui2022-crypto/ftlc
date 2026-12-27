#!/bin/sh
# These objects never cross the host ABI. Their inline constructors,
# destructors and allocator helpers must remain private in each TU.
set -eu
export LC_ALL=C OMP_NUM_THREADS=3 OMP_DYNAMIC=false OMP_WAIT_POLICY=passive
c=$(realpath "$1")
host=${CXX:-g++}
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
cd "$d"
cat >api.cppm <<'EOF'
module;
#include <map>
#include <vector>
#include <optional>
export module api;
export inline int answer(){std::vector<int> row{42};return row.front();}
EOF
cat >kernel.h <<'EOF'
#include <deque>
#include <map>
#include <optional>
#include <unordered_map>
#include <string>
#include <vector>
inline int compute(int n) {
    std::map<int,int> a;
    std::unordered_map<int,int> b;
    std::optional<int> c;
    std::deque<int> d;
    std::vector<int> v;
    std::string s;
    for (int i=0;i<n;++i) {
        a[i]=i;
        b[i]=i;
        c.emplace(i);
        d.push_back(i);
        v.push_back(i);
        s+='x';
    }
    int sum=0;
    for (int i=0;i<n;++i) {
        sum+=a[i]+b[i]+d.front()+v[i]+(s[i]=='x');
        d.pop_front();
    }
    for(auto& p:a) sum+=p.second;
    a.erase(2);
    b.erase(3);
    return sum+*c+a.size()+b.size()+d.size();
}
EOF
cat >other.cpp <<'EOF'
#include "kernel.h"
import api;
int other(int n){return compute(n)+answer();}
EOF
cat >main.cpp <<'EOF'
#include "kernel.h"
import api;
int other(int);
int main(){
    for (int n : {4,31,40,129,3000}) {
        int expected=5*n*(n-1)/2+4*n-3;
        if (other(n)!=expected+42 || compute(n)!=expected || answer()!=42) return 1;
    }
    int sum=0;
    #pragma omp parallel for reduction(+:sum)
    for (int i=0;i<36;i++) {
        std::optional<int> p;
        p.emplace(i);
        sum+=*p+compute(i+4);
    }
    int reference=630;
    for (int n=4;n<40;++n) reference+=5*n*(n-1)/2+4*n-3;
    return sum!=reference;
}
EOF
build(){ "$c" -std=c++26 -fmodules -fopenmp "$@"; }
build -O2 -c api.cppm -o api.o
build -O0 -c other.cpp -o other.o
build -O3 -c main.cpp -o main.o
if nm -g --defined-only other.o main.o | grep -E '__ftl_(um_|str_|vec_|bt_|node_)';then exit 1;fi
build api.o other.o main.o -o main
./main
cat >bad.cpp <<'EOF'
#include <map>
std::map<int,int> invalid(){return {};}
EOF
if build -c bad.cpp -o invalid.o >err 2>&1;then exit 1;fi
grep -E 'unsupported|cannot encode' err
cat >local.cpp <<'EOF'
#include "kernel.h"
extern "C" int exercise(int n) {
    std::vector<int> v;
    v.push_back(42);
    for (int i=1;i<n;++i) {
        v.emplace_back(v[0]);
        if (v.back()!=42) return -1;
    }
    return compute(n);
}
struct Guard {~Guard();};
extern "C" int fill(int kind) {
    Guard g;
    if(kind==0) {std::map<int,int> a;for(int i=0;i<50;i++)a[i]=i;return a.size();}
    if(kind==1) {std::unordered_map<int,int> a;for(int i=0;i<50;i++)a[i]=i;return a.size();}
    std::deque<int> a;
    for(int i=0;i<50;i++)a.push_back(i);
    return a.size();
}
EOF
cat >host.cpp <<'EOF'
#include <cstdlib>
#include <new>
extern "C" void* __real_malloc(unsigned long);
extern "C" void __real_free(void*);
static int live, calls, fail, dtors;
struct Guard {~Guard();};
Guard::~Guard(){++dtors;}
extern "C" void* __wrap_malloc(unsigned long n){
    ++calls; if(fail && calls>=fail)return nullptr;
    void* p=__real_malloc(n);
    live+=p!=nullptr;
    return p;
}
extern "C" void __wrap_free(void* p){if(p)--live;__real_free(p);}
extern "C" int exercise(int),fill(int);
int main(){
    constexpr int n=3000;
    if(exercise(n)!=5*n*(n-1)/2+4*n-3 || live || !calls) return 1;
    for(int k=0;k<3;k++){
        fail=0; calls=0;
        if(fill(k)!=50 || live || !calls) return 2;
        int allocations=calls;
        for(fail=1;fail<=allocations;++fail){
            calls=dtors=0;
            try{fill(k);return 3;}catch(const std::bad_alloc&){}
            if(dtors!=1 || live) return 4;
        }
    }
}
EOF
for opt in -O0 -O3; do
    "$c" --native-link -fnative-cxx -std=c++23 "$opt" -c local.cpp -o local.o
    "$host" -std=c++23 "$opt" host.cpp local.o -Wl,--wrap=malloc,--wrap=free -o local
    ./local
done
