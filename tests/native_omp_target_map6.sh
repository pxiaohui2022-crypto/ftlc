#!/bin/sh
# Host-only OpenMP 6.0. Inspect the real GOMP flags as a synchronous
# fallback alone cannot distinguish the two branches of nowait(expr).
set -eu
ulimit -c 0
c=$(realpath "$1")
cc=${CC:-gcc}
cxx=${CXX:-g++}
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
cd "$d"
export OMP_TARGET_OFFLOAD=DISABLED OMP_DYNAMIC=false FTLC_NOCACHE=1
cat >audit.c <<'END'
#include <assert.h>
static void *base;
static unsigned long length;
static unsigned kind,flags,seen;
void expect(void *p,unsigned long n,unsigned k,unsigned f) {base=p; length=n; kind=k; flags=f;}
int calls(void) {return seen;}
static void check(unsigned long n,void **p,unsigned long *s,unsigned short *k,unsigned f) {
    assert(n==1 && p[0]==base && s[0]==length && (k[0]&255)==kind && f==flags);
    ++seen;
}
typedef void (*worker)(void*);
extern void __real_GOMP_target_ext(int,worker,unsigned long,void**,unsigned long*,unsigned short*,unsigned,void**,void**);
void __wrap_GOMP_target_ext(int dev,worker fn,unsigned long n,void **p,unsigned long *s,
                            unsigned short *k,unsigned f,void **deps,void **args) {
    assert(n && (k[0]&255)==12);
    check(n-1,p+1,s+1,k+1,f);
    __real_GOMP_target_ext(dev,fn,n,p,s,k,f,deps,args);
}
#define CHECK(op) \
    extern void __real_##op(int,unsigned long,void**,unsigned long*,unsigned short*,unsigned,void**); \
    void __wrap_##op(int dev,unsigned long n,void **p,unsigned long *s,unsigned short *k,unsigned f,void **deps) { \
        check(n,p,s,k,f); \
        __real_##op(dev,n,p,s,k,f,deps); \
    }
CHECK(GOMP_target_enter_exit_data)
CHECK(GOMP_target_update_ext)
END
cat >cases.c <<'END'
#include <omp.h>
#ifdef __cplusplus
extern "C" {
#endif
void expect(void*,unsigned long,unsigned,unsigned);
int calls(void);
#ifdef __cplusplus
}
#endif
int main(void) {
    int x=3, a[6]={0}, *p=a, *orig=&x;
    for (int d=0;d<2;++d) {
        int f=d;
        expect(&x,sizeof(x),1,d);
        #pragma omp target enter data map(self,to:x) nowait(f++)
        #pragma omp taskwait
        if(f!=d+1) return 1;
        expect(&x,sizeof(x),3,d);
        #pragma omp target map(self:x) nowait(--f)
        { if(&x==orig) x+=4; }
        #pragma omp taskwait
        if(f!=d || x!=7+4*d) return 2;
        expect(&x,sizeof(x),6,d);
        #pragma omp target map(present:x) nowait(d)
        { if(&x!=orig) x=-1; }
        #pragma omp taskwait
        expect(&x,sizeof(x),2,d);
        #pragma omp target update from(x) nowait(d)
        #pragma omp taskwait
        expect(&x,sizeof(x),2,d|2);
        #pragma omp target exit data map(from:x) nowait(d)
        #pragma omp taskwait
    }
    expect(a,sizeof(a),3,0);
    #pragma omp target map(self:a[:])
    { a[3]=8; }
    #pragma omp target data map(tofrom:a[0:6])
    {
        expect(a,0,15,0);
        #pragma omp target map(p[:])
        { p[3]+=2; }
        expect(a+2,0,15,0);
        #pragma omp target map(storage:p[2:])
        { p[3]*=4; }
    }
    int self=4;
    expect(&self,sizeof(self),3,0);
    #pragma omp target map(self)
    { self*=2; }
    return x!=11 || self!=8 || a[3]!=40 || calls()!=14;
}
END
cp cases.c cases.cpp
"$cc" -O2 -c audit.c -o audit.o
for lang in c cpp; do
    if [ "$lang" = c ]; then host=$cc; std=c17; else host=$cxx; std=c++20; fi
    for opt in -O0 -O3; do
        "$c" -std="$std" "$opt" -Werror -fopenmp -c cases."$lang" -o cases.o
        "$host" -fopenmp -Wl,--wrap=GOMP_target_ext,--wrap=GOMP_target_update_ext,--wrap=GOMP_target_enter_exit_data \
            cases.o audit.o -o run
        ./run
    done
    bad() {
        printf 'void bad(int *p){\n#pragma omp target %s\n{}\n}\n' "$1" >bad."$lang"
        if "$c" -fopenmp -std="$std" -c bad."$lang" -o bad.o 2>log; then
            echo "accepted invalid map $1"; exit 1
        fi
        grep -q "$2" log || { cat log; exit 1; }
    }
    bad 'map(self:p[:2]) map(to:p[2:2])' 'inconsistent OpenMP self'
    bad 'map(self,self:p[:2])' 'repeated OpenMP map modifier'
    bad 'map(self,:p[:2])' 'missing OpenMP map modifier'
    bad 'map(tofrom:p[:])' 'pointer section requires a length'
    bad 'map(p[:2]) nowait()' 'empty OpenMP target expression'
done
echo 'native OpenMP target mapping and conditional nowait passed'
