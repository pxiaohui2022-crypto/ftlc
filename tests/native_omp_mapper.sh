#!/bin/sh
# Audit actual libgomp mapping addresses and lengths before the initial-device
# fallback. Host execution alone would hide errors in the map descriptor.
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
#include <stdio.h>
#include <stdlib.h>
static struct row {void *ptr; unsigned long size; unsigned short kind;} want[32];
static unsigned long count;
static int calls;
void expect(void *p,unsigned long n,unsigned short t) {
    want[count++]=(struct row){p,n,t};
}
int result(int n){return count || calls!=n;}
static void audit(unsigned long n,void **p,unsigned long *z,unsigned short *t) {
    /* FTLC workers also receive a firstprivate closure. */
    if (n && (t[0]&255)==12) {--n; ++p; ++z; ++t;}
    if (n!=count) {
        fprintf(stderr,"map %d got %lu entries, expected %lu\n",calls,n,count);
        exit(1);
    }
    for (unsigned long i=0;i<n;++i) {
        struct row r=want[i];
        if (p[i]!=r.ptr || z[i]!=r.size || t[i]!=r.kind) {
            fprintf(stderr,"map %d[%lu] got %p %lu %u, expected %p %lu %u\n",
                    calls,i,p[i],z[i],t[i],r.ptr,r.size,r.kind);
            exit(2);
        }
    }
    ++calls;
    count=0;
}
typedef void (*worker)(void *);
extern void __real_GOMP_target_ext(int,worker,unsigned long,void**,unsigned long*,unsigned short*,unsigned,void**,void**);
void __wrap_GOMP_target_ext(int dev,worker fn,unsigned long n,void **p,unsigned long *z,
                           unsigned short *t,unsigned flags,void **dep,void **args) {
    audit(n,p,z,t);
    __real_GOMP_target_ext(dev,fn,n,p,z,t,flags,dep,args);
}
extern void __real_GOMP_target_data_ext(int,unsigned long,void**,unsigned long*,unsigned short*);
void __wrap_GOMP_target_data_ext(int dev,unsigned long n,void **p,unsigned long *z,unsigned short *t) {
    audit(n,p,z,t);
    __real_GOMP_target_data_ext(dev,n,p,z,t);
}
#define AUDIT_MOTION(op) \
    extern void __real_##op(int,unsigned long,void**,unsigned long*,unsigned short*,unsigned,void**); \
    void __wrap_##op(int dev,unsigned long n,void **p,unsigned long *z,unsigned short *t,unsigned f,void **d) { \
        audit(n,p,z,t); \
        __real_##op(dev,n,p,z,t,f,d); \
    }
AUDIT_MOTION(GOMP_target_enter_exit_data)
AUDIT_MOTION(GOMP_target_update_ext)
END
cat >cases.c <<'END'
#include <omp.h>
#ifdef __cplusplus
extern "C" {
#endif
void expect(void*,unsigned long,unsigned short);
int result(int);
#ifdef __cplusplus
}
#endif
typedef struct Block {int n; double *p; int tag; int a[6];} Block;
#pragma omp declare mapper(vec: Block v) map(tofrom:v.tag,v.p[2:v.n]) map(to:v.n)
#pragma omp declare mapper(all: Block v) map(tofrom:v,v.p[1:v.n])
int main(void) {
    double a[7]={0};
    Block b={5,a,4,{0}};
    for (int j=0;j<2;++j) {
        if (j) b.n=0;
        expect(&b,3,796);
        expect(&b.n,4,513);
        expect(&b.p,8,768);
        expect(&b.tag,4,515);
        expect(b.p+2,8*b.n,b.n?771:783);
        expect(&b.p,16,848);
        #pragma omp target map(mapper(vec),tofrom:b)
        { for(int i=0;i<b.n;++i) b.p[i+2]=i+0.5; b.tag+=3; }
    }
    if (b.tag!=10 || a[0] || a[1] || a[2]!=0.5 || a[6]!=4.5) return 10;
    b.n=4;
    expect(&b,sizeof(b),771);
    expect(b.p+1,32,771);
    expect(&b.p,8,848);
    #pragma omp target map(mapper(all),tofrom:b)
    { b.p[b.n]+=3; }
    if (a[4]!=5.5) return 11;
    #pragma omp declare mapper(Block v) map(tofrom:v.a[1:3],v.tag) map(to:v.n)
    expect(&b,3,796);
    expect(&b.n,4,513);
    expect(&b.tag,4,515);
    expect(&b.a[1],12,515);
    #pragma omp target map(tofrom:b)
    { b.a[3]=b.n+b.tag; }
    if (b.a[3]!=14) return 12;
    expect(&b,3,796);
    expect(&b.n,4,513);
    expect(&b.tag,4,515);
    expect(&b.a[1],12,515);
    #pragma omp target
    { b.a[2]=b.n-b.tag; }
    if (b.a[2]!=-6) return 13;
    /* Use the equivalent explicit component lists on GCC releases that
       only expand user-defined mappers on target regions. */
    for (int enter=0;enter<2;++enter) {
        expect(&b,3,796);
        expect(&b.n,4,513);
        expect(&b.p,0,783);
        expect(&b.tag,4,enter?513:515);
        expect(b.p+2,32,enter?769:771);
        expect(&b.p,16,848);
        if (enter) {
#ifdef COMPONENTS
            #pragma omp target enter data map(to:b.n,b.p[2:b.n],b.tag)
#else
            #pragma omp target enter data map(mapper(vec),to:b)
#endif
        } else {
#ifdef COMPONENTS
            #pragma omp target data map(to:b.n) map(tofrom:b.p[2:b.n],b.tag)
#else
            #pragma omp target data map(mapper(vec),tofrom:b)
#endif
            { b.tag+=1; }
        }
    }
    expect(&b.tag,4,513);
    expect(b.p+2,32,769);
    expect(&b.n,4,513);
#ifdef COMPONENTS
    #pragma omp target update to(b.n,b.p[2:b.n],b.tag)
#else
    #pragma omp target update to(mapper(vec):b)
#endif
    expect(&b.tag,4,514);
    expect(b.p+2,32,770);
#ifdef COMPONENTS
    #pragma omp target update from(b.p[2:b.n],b.tag)
#else
    #pragma omp target update from(mapper(vec):b)
#endif
    expect(&b.n,4,535);
    expect(&b.p,0,783);
    expect(&b.tag,4,514);
    expect(b.p+2,32,770);
    expect(&b.p,16,849);
#ifdef COMPONENTS
    #pragma omp target exit data map(release:b.n) map(from:b.p[2:b.n],b.tag)
#else
    #pragma omp target exit data map(mapper(vec),from:b)
#endif
    return result(10);
}
END
cp cases.c cases.cpp
"$cc" -O2 -c audit.c -o audit.o
for ext in c cpp; do
    host=$cc
    std=-std=c17
    if [ "$ext" = cpp ]; then host=$cxx; std=-std=c++20; fi
    for compiler in "$c" "$host"; do
        flags=
        if [ "$compiler" = "$host" ]; then
            if [ "$("$host" -dumpversion | cut -d. -f1)" -lt 16 ]; then continue; fi
            flags=-DCOMPONENTS
        fi
        for opt in -O0 -O3; do
            echo "$compiler $std $opt"
            "$compiler" "$std" -fopenmp "$opt" $flags -c "cases.$ext" -o cases.o
            "$host" -fopenmp -Wl,--wrap=GOMP_target_ext -Wl,--wrap=GOMP_target_data_ext \
                -Wl,--wrap=GOMP_target_update_ext -Wl,--wrap=GOMP_target_enter_exit_data cases.o audit.o -o check
            timeout 10s ./check
        done
    done
    reject() {
        cat >"bad.$ext" <<END
typedef struct One { int n; double *p; } One;
typedef struct Two { int n; double *p; } Two;
#pragma omp declare mapper(vec: One v) map($1)
$2
void bad(void) {
    One x={0}; Two y={0};
    #pragma omp target map(mapper($3),tofrom:$4)
    { $4.n++; }
}
END
        if "$c" "$std" -fopenmp -c "bad.$ext" -o bad.o 2>err; then exit 1; fi
        grep -q "$5" err || { cat err; exit 1; }
    }
    reject v.n '' vec y 'mapper type does not match'
    reject v.n '' other x 'unknown OpenMP mapper'
    reject v.n '#pragma omp declare mapper(vec: One a) map(a.n)' vec x 'duplicate OpenMP mapper'
    reject x.n '' vec x 'expected the OpenMP mapper variable'
    reject v.n,v.n '' vec x 'repeated OpenMP mapper member'
    reject 'v.p[0:]' '' vec x 'pointer section requires a length'
done
echo 'native OpenMP mapper tests passed'
