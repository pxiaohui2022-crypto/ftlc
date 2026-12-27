#!/bin/sh
set -eu
c=$(realpath "$1")
host=${CXX:-g++}
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
cd "$d"
cat >api.cpp <<'EOF'
#include <string>
#include <vector>
extern "C" void fail_second();
extern "C" void record(int);
extern "C" void observe(const void*);
struct Guard { int id; ~Guard(){record(id);} };
using Row=std::vector<double>;
struct Table { Row a; Row b; };
struct Mixed { Row a; std::string b; };
void partial(int n){
    fail_second();
    if(n==0){Table p{Row(8),Row(9)};observe(&p);}
    if(n==1){Mixed p{Row(8),std::string(56,'x')};observe(&p);}
    if(n==2){Guard g{1};Table p{Row(8),Row(9)};observe(&p);}
    if(n==3){Guard g{1};Mixed p{Row(8),std::string(56,'x')};observe(&p);}
    if(n==4){Guard g{1};Row a(8);Row b(9);observe(&a);observe(&b);}
}
void copy(){
    Mixed first{Row(8),std::string(40,'b')};
    Guard g{1};
    fail_second();
    Mixed other=first;
    observe(&other);
}
EOF
cat >main.cpp <<'EOF'
#include <cstdlib>
#include <new>
#include <exception>
static int live,fail,trace;
extern "C" void fail_second(){fail=2;}
extern "C" void observe(const void*){}
extern "C" void record(int id){trace=trace*10+id+4*std::uncaught_exceptions();}
void* operator new(unsigned long n){
    if(fail && !--fail)throw std::bad_alloc();
    void* p=std::malloc(n?n:1);
    if(!p)throw std::bad_alloc();
    ++live;
    return p;
}
void operator delete(void* p)noexcept{if(p){--live;std::free(p);}}
void operator delete(void* p,unsigned long)noexcept{::operator delete(p);}
void partial(int);
void copy();
int main(){
    for(int n=0;n<6;++n){
        trace=0;
        int baseline=live;
        try {if(n==5)copy();else partial(n);return 1;}
        catch(const std::bad_alloc&){}
        if(fail || trace!=(n<2?0:5) || live!=baseline)return 10+n;
    }
}
EOF
for opt in -O0 -O3; do
    "$c" --native-link -fnative-cxx -fgnu-vector-abi -fgnu-string-abi -std=c++23 "$opt" -c api.cpp -o api.o
    "$host" -std=c++23 "$opt" main.cpp api.o -o test
    ./test
    "$host" -std=c++23 "$opt" main.cpp api.cpp -o reference
    ./reference
done
echo 'native partial construction tests passed'
