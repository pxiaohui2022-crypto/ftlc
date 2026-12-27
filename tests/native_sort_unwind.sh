#!/bin/sh
set -eu
c=$(realpath "$1")
host=${CXX:-g++}
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
cd "$d"
cat >sort.cpp <<'EOF'
#include <algorithm>
extern "C" int before(int,int);
extern "C" void record(int);
struct Guard {int id; ~Guard(){record(id);}};
void reorder(int* a,int n,bool stable){
    Guard g{1};
    auto cmp=[](int x,int y){return before(x,y)!=0;};
    if(stable)std::stable_sort(a,a+n,cmp);
    else std::sort(a,a+n,cmp);
}
EOF
cat >host.cpp <<'EOF'
#include <exception>
#include <initializer_list>
static int trace,live,calls;
static bool deny;
extern "C" void* __real_malloc(unsigned long);
extern "C" void __real_free(void*);
extern "C" void* __wrap_malloc(unsigned long n){
    if(deny)return nullptr;
    void* p=__real_malloc(n);
    if(p)++live;
    return p;
}
extern "C" void __wrap_free(void* p){if(p)--live;__real_free(p);}
extern "C" int before(int x,int y){if(++calls==4)throw 7;return x<y;}
extern "C" void record(int x){trace=trace*10+x+4*std::uncaught_exceptions();}
void reorder(int*,int,bool);
int main(){
    for(bool stable : {false,true})for(bool fail : {false,true})for(int n : {8,128}){
        int a[128];
        for(int i=0;i<n;++i)a[i]=(i*13)%17;
        trace=calls=0;
        deny=fail;
        try {reorder(a,n,stable);return 1;}
        catch(int x){if(x!=7)return 2;}
        deny=false;
        if(trace!=5 || live!=0 || calls!=4)return 3;
    }
}
EOF
for opt in -O0 -O3; do
    "$c" --native-link -fnative-cxx -std=c++23 "$opt" -c sort.cpp -o sort.o
    "$host" -std=c++23 "$opt" host.cpp sort.o -Wl,--wrap=malloc,--wrap=free -o run
    ./run
done
echo 'native sort callback unwind tests passed'
