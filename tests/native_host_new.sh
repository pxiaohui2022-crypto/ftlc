#!/bin/sh
set -eu
export LC_ALL=C OMP_NUM_THREADS=2 OMP_DYNAMIC=false OMP_WAIT_POLICY=passive
c=$(realpath "$1")
host=${CXX:-g++}
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
cd "$d"
cat >mem.cpp <<'EOF'
#include <new>
struct Guard{int id; ~Guard();};
extern "C" void fail(int);
struct Test{int m; Test(int n):m(n){fail(n);} ~Test(){fail(-1);}};
extern "C" int load(int n) {
 Guard g{1};
 Test *p=new Test(n); int val=p->m; delete p; return val;
}
extern "C" int loadint(int n) {
 Guard g{2};int *p=new int(n);int val=*p;delete p;return val;
}
extern "C" int loadarray(int n) {
 Guard g{3};int *p=new int[n]();p[n-1]=5;int val=p[0]+p[n-1];delete[] p;return val;
}
extern "C" int loadalign(int n) {
 struct alignas(128) Wide {int x;};Wide *q=new Wide{n};int val=(unsigned long)q%128+q->x;delete q;return val;
}
extern "C" int loadnothrow(int n){
 int *p=new(std::nothrow) int(n); if(!p)return 0;int val=*p;delete p;return val;
}
EOF
cat >mmain.cpp <<'EOF'
#include <cstdlib>
#include <new>
static int balance,seq,dtors;static bool block;
void *operator new(unsigned long n){if(block)throw std::bad_alloc();balance++;return std::malloc(n?n:1);}
void operator delete(void *p)noexcept{if(p){balance--;std::free(p);}}
void operator delete(void *p,unsigned long)noexcept{::operator delete(p);}
struct Guard{int id; ~Guard();};Guard::~Guard(){seq=10*seq+id;}
extern "C" void fail(int n){if(n==-1)dtors++;if(n==7)throw 7;}
extern "C" int load(int),loadint(int),loadarray(int),loadalign(int),loadnothrow(int);
int main(){
  int old=balance;
  if(load(2)!=2 || dtors!=1 || balance!=old || seq!=1)return 1;
  try{load(7);return 2;}catch(int x){if(x!=7)return 3;}
  if(balance!=old || seq!=11 || dtors!=1)return 4;
  if(loadint(5)!=5||loadarray(3)!=5||loadalign(14)!=14||loadnothrow(8)!=8||balance!=old)return 5;
  try{loadarray(-3);return 6;}catch(const std::bad_array_new_length&){}
  block=true;
  if(loadnothrow(2)!=0)return 7;
  try{loadint(4);return 8;}catch(const std::bad_alloc&){}
  if(balance!=old||seq!=112332)return 9;
}
EOF
cat >worker.cpp <<'EOF'
#include <omp.h>
extern "C" int work(int n){
    int result=0;
    #pragma omp parallel for reduction(+:result) num_threads(2)
    for(int i=0;i<n;++i) {
        int* p=new int(i);
        result+=*p;
        delete p;
    }
    return result;
}
EOF
cat >wmain.cpp <<'EOF'
#include <cstdlib>
#include <exception>
#include <new>
extern "C" int work(int);
static bool fail;
void *operator new(unsigned long n){if(fail)throw std::bad_alloc();return std::malloc(n?n:1);}
void operator delete(void* p) noexcept{std::free(p);}
void operator delete(void* p,unsigned long) noexcept{std::free(p);}
int main(){
    if (work(32)!=496)return 1;
    std::set_terminate([](){std::_Exit(77);});
    fail=true;
    try { work(1); } catch(...) { return 2; }
    return 3;
}
EOF
cat >static.cpp <<'EOF'
int read() {
    struct Holder {
        int* p;
        Holder():p(new int(42)){}
        ~Holder(){delete p;}
    };
    static Holder h;
    return *h.p;
}
int main(){return read()!=42 || read()!=42;}
EOF
cat >array.cpp <<'EOF'
struct Guard {~Guard();};
extern "C" int next();
extern "C" void released(int);
struct Item {
    int id;
    Item():id(next()){}
    ~Item(){released(id);}
};
extern "C" int make(int n) {
    Guard g;
    Item* p=new Item[n];
    int id=p[n-1].id;
    delete[] p;
    return id;
}
EOF
cat >array_main.cpp <<'EOF'
#include <cstdlib>
#include <new>
static int live,count,fail,seq;
void* operator new[](unsigned long n) {
    void* p=std::malloc(n?n:1);
    if(!p)throw std::bad_alloc();
    ++live;
    return p;
}
void operator delete[](void* p) noexcept {if(p){--live;std::free(p);}}
void operator delete[](void* p,unsigned long) noexcept {::operator delete[](p);}
struct Guard {~Guard();};
Guard::~Guard(){seq=10*seq+9;}
extern "C" int next(){if(++count==fail)throw count;return count;}
extern "C" void released(int i){seq=10*seq+i;}
extern "C" int make(int);
int main(){
    int expected[]={43219,9,19,219,3219};
    for(fail=0;fail<=4;++fail){
        seq=count=0;
        try{if(make(4)!=4 || fail)return 1;}catch(int n){if(n!=fail)return 2;}
        if(live || seq!=expected[fail])return 3;
    }
}
EOF

for opt in -O0 -O3; do
    "$c" --native-link -std=c++23 -fnative-cxx "$opt" -c mem.cpp -o mem.o
    "$host" -std=c++23 "$opt" mmain.cpp mem.o -o mem
    ./mem
    "$c" -std=c++23 -fopenmp -fnative-cxx "$opt" -c worker.cpp -o worker.o
    "$host" -std=c++23 "$opt" wmain.cpp worker.o -fopenmp -o work
    # A failed allocation on the master thread must terminate inside
    # the worker, even when the caller could catch the exception.
    rc=0; ./work || rc=$?
    test "$rc" = 77
    "$c" -std=c++23 -fopenmp -fnative-cxx "$opt" static.cpp -o static
    ./static
    "$c" --native-link -std=c++23 -fnative-cxx "$opt" -c array.cpp -o array.o
    "$host" -std=c++23 "$opt" array_main.cpp array.o -o array
    ./array
done
