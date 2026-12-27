#!/bin/sh
set -eu
ulimit -c 0
c=$(realpath "$1")
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
cd "$d"
export OMP_DYNAMIC=false OMP_WAIT_POLICY=passive OMP_NUM_THREADS=4
cat >thpriv.cpp <<'SRC'
#include <omp.h>
#include <cstdio>
int x=9, same=42, y=-3;
static int a[4]={1,2,3,4};
#pragma omp threadprivate(x,a,y)
int run(int n) {
  static int key=40;
  #pragma omp threadprivate(key)
  int failure=0, sum=0;
  int* ps[4]={};
  x=30; key=55; a[1]=51;
  #pragma omp parallel num_threads(n) copyin(x,a,key) reduction(+:failure)
  {
    int t=omp_get_thread_num();
    if (key!=55 || x!=30 || a[1]!=51 || y!=-3) ++failure;
    ps[t]=&x;
    if(!t) same=39;
    #pragma omp barrier
    if(same!=39) ++failure;
    x+=t; key+=2*t; a[2]+=t;
  }
  #pragma omp parallel num_threads(n) reduction(+:failure,sum)
  {
    int t=omp_get_thread_num();
    if (ps[t]!=&x || key!=55+2*t || x!=30+t || a[2]!=3+t) ++failure;
    sum+=key+x+a[2];
    #pragma omp single copyprivate(y)
    {y=90;}
    if(y!=90) ++failure;
  }
  if (sum!=n*88+2*(n-1)*n || failure || y!=90 || same!=39) return 1;
  for(int t=1;t<n;++t) if(ps[t]==&x) return 2;
  std::printf("%d %d %d %d\n",sum,key,x,y);
  return 0;
}
int main(){ return run(4); }
SRC
cat >thclass.cpp <<'SRC'
#include <omp.h>
struct S{
  static int count;
  #pragma omp threadprivate(count)
};
int S::count=7;
int main(){
  int errors=0;
  #pragma omp parallel num_threads(4) reduction(+:errors)
  {
    int t=omp_get_thread_num();
    if(S::count!=7) ++errors;
    S::count=t;
    #pragma omp barrier
    if(S::count!=t) ++errors;
  }
  return errors || S::count!=0;
}
SRC
cat >thc.c <<'SRC'
#include <omp.h>
static int x = 42, v[3]={1,2,3}, shared;
#pragma omp threadprivate(x,v)
int main(void){
 int failures=0;
 static int count;
 #pragma omp threadprivate(count)
 v[2]=40; x=11; count=21;
 #pragma omp parallel num_threads(4) copyin(x,v,count) reduction(+:failures)
 {
    int t=omp_get_thread_num();
    if(x!=11 || v[2]!=40 || count!=21) ++failures;
    v[2]+=t; x+=t; ++count;
    if(!t) shared=5;
    #pragma omp barrier
    if(x!=11+t || v[2]!=40+t || count!=22 || shared!=5) ++failures;
 }
 return failures || x!=11 || v[2]!=40 || count!=22 || shared!=5;
}
SRC
cat >tlslink.hpp <<'SRC'
#include <omp.h>
extern int x;
#pragma omp threadprivate(x)
namespace source {
  struct S {
    static int counter;
    #pragma omp threadprivate(counter)
  };
  extern int z;
}
#pragma omp threadprivate(source::z)
extern "C" int initialized() noexcept;
extern "C" int* update(int) noexcept;
SRC
cat >tlsowner.cpp <<'SRC'
#include "tlslink.hpp"
int x = 5;
namespace source {
  int z = 11;
  int S::counter = initialized();
}
extern "C" int* update(int t) noexcept {
  ++x;
  source::z += 2;
  source::S::counter += t;
  return &source::S::counter;
}
SRC
cat >tlsuser.cpp <<'SRC'
#include "tlslink.hpp"
extern "C" int initialized() noexcept { return 9 + omp_get_thread_num(); }
int main(){
  int bad=0;
  #pragma omp parallel num_threads(4) reduction(+:bad)
  {
    int t=omp_get_thread_num();
    if(source::S::counter!=9+t || source::z!=11 || x!=5) ++bad;
    int *p=update(t);
    #pragma omp barrier
    if(p!=&source::S::counter || *p!=9+2*t || source::z!=13 || x!=6) ++bad;
  }
  return bad || x!=6 || source::S::counter!=9 || source::z!=13;
}
SRC
for opt in -O0 -O3; do
    for f in thpriv.cpp thclass.cpp thc.c; do
        host=${CXX:-g++}
        std=-std=c++20
        if [ "$f" = thc.c ]; then host=${CC:-gcc}; std=-std=c17; fi
        "$host" "$std" -fopenmp "$opt" "$f" -o reference
        "$c" "$std" -fopenmp "$opt" "$f" -o native
        ./reference >ref
        ./native >out
        cmp ref out
    done
done
host=${CXX:-g++}
for opt in -O0 -O3; do
  for f in tlsowner tlsuser; do
    "$host" -std=c++20 -fopenmp -fPIC "$opt" -c "$f.cpp" -o "$f.g.o"
    "$c" -std=c++20 -fopenmp -fPIC "$opt" -c "$f.cpp" -o "$f.f.o"
  done
  readelf -sW tlsowner.f.o | grep 'TLS *GLOBAL .*_ZN6source1S7counterE'
  for a in f g; do
    for b in f g; do
      "$host" -fopenmp tlsowner.$a.o tlsuser.$b.o -o native
      ./native
    done
  done
done
reject() {
    printf '%b\n' "$1" >bad.cpp
    if "$c" -std=c++23 -c -fopenmp bad.cpp -o bad.o 2>err; then
        echo "accepted $1"; exit 1
    fi
    grep -Eq 'OpenMP|threadprivate|TLS' err
}
reject 'int main(){int x;\n#pragma omp threadprivate(x)\n}'
reject 'int main(){\n#pragma omp threadprivate(absent)\n}'
reject 'int main(){static int x; ++x;\n#pragma omp threadprivate(x)\n}'
reject 'int x; int f(){return x;}\n#pragma omp threadprivate(x)'
reject 'class A { int x;\n#pragma omp threadprivate(x)\n};'
reject 'static int x;\n#pragma omp threadprivate(x)\nint main(){\n#pragma omp parallel shared(x)\n {} }'
# OpenMP 5.2 section 5.2 requires matching block scopes and forbids references.
reject 'int main(){static int x; {\n#pragma omp threadprivate(x)\n}}'
reject 'int x; int& r=x;\n#pragma omp threadprivate(r)'
