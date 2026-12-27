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
#include <omp.h>
#include <stdio.h>
#include <stdlib.h>
typedef struct M { int n, last; double *row[35]; } M;
static M *b;
static int calls,allocations,active;
void start(M *p){b=p;}
int complete(void){return calls==4 && allocations>0 && active==0;}
extern void *__real_omp_aligned_alloc(size_t,size_t,omp_allocator_handle_t);
extern void __real_omp_free(void*,omp_allocator_handle_t);
void *__wrap_omp_aligned_alloc(size_t a,size_t n,omp_allocator_handle_t h) {
    ++allocations; ++active;
    return __real_omp_aligned_alloc(a,n,h);
}
void __wrap_omp_free(void *p,omp_allocator_handle_t h) {
    if (--active<0 || !p) abort();
    __real_omp_free(p,h);
}
typedef void (*worker)(void *);
extern void __real_GOMP_target_ext(int,worker,unsigned long,void**,unsigned long*,unsigned short*,unsigned,void**,void**);
void __wrap_GOMP_target_ext(int dev,worker fn,unsigned long n,void **p,unsigned long *z,
                           unsigned short *t,unsigned flags,void **dep,void **args) {
    unsigned long j=1;
    if (!n || (t[0]&255)!=12) abort();
#define ROW(ptr,size,kind) do { \
    if (j>=n || p[j]!=(void*)(ptr) || z[j]!=(size) || t[j]!=(kind)) { \
        fprintf(stderr,"bad map %d row %lu of %lu\n",calls,j,n); exit(1); \
    } ++j; \
} while (0)
    if (calls==3) {
        ROW(b,2,796); ROW(&b->n,4,513); ROW(&b->row,sizeof(b->row),768);
        for (int i=0;i<3;++i) for (int k=0;k<2;++k) {
            int r=2*i+k;
            ROW(b->row[r]+1,b->n*8,771); ROW(&b->row[r],8,848);
        }
    } else {
        ROW(b,sizeof(M),calls==1?769:771);
        if (calls==1) {
            for (int r=b->last-1;r>1;r-=2) {
                ROW(b->row[r],b->n*8,770); ROW(&b->row[r],0,848);
            }
        } else {
            for (int r=2;r<b->last;r+=2) {
                ROW(b->row[r]+1,b->n*8,771); ROW(&b->row[r],8,848);
            }
        }
    }
    if (j!=n) abort();
    ++calls;
    __real_GOMP_target_ext(dev,fn,n,p,z,t,flags,dep,args);
}
END
cat >cases.c <<'END'
#include <omp.h>
typedef struct M { int n, last; double *row[35]; } M;
#pragma omp declare mapper(M v) map(v) map(iterator(i=2:v.last:2), tofrom:v.row[i][1:v.n])
#pragma omp declare mapper(back:M v) map(to:v) map(iterator(int i=v.last-1:1:-2), from:v.row[i][0:v.n])
#pragma omp declare mapper(grid:M v) map(to:v.n) map(iterator(i=0:3,k=0:2), tofrom:v.row[2*i+k][1:v.n])
#ifdef __cplusplus
extern "C" {
#endif
void start(M *);
int complete(void);
#ifdef __cplusplus
}
#endif
int main(void) {
    double a[35][4]={0};
    M b={3,35};
    for(int i=0;i<35;++i) b.row[i]=a[i];
    start(&b);
    #pragma omp target
    { for(int i=2;i<b.last;i+=2) for (int j=1;j<=b.n;++j) b.row[i][j]=i+j; }
    if (a[22][1]!=23 || a[23][1] || a[34][3]!=37) return 1;
    #pragma omp target nowait map(mapper(back),tofrom:b)
    { b.row[34][0]=11; }
    #pragma omp taskwait
    if (a[34][0]!=11) return 2;
    b.last=1;
    #pragma omp target map(tofrom:b)
    { b.last=0; }
    if (b.last) return 3;
    #pragma omp target map(mapper(grid),tofrom:b)
    { b.row[5][1]=15; }
    return a[5][1]!=15 || !complete();
}
END
cp cases.c cases.cpp
"$cc" -O2 -fopenmp -c audit.c -o audit.o
for ext in c cpp; do
    host=$cc
    std=-std=c17
    if [ "$ext" = cpp ]; then host=$cxx; std=-std=c++20; fi
    for opt in -O0 -O3; do
        "$c" "$std" -fopenmp "$opt" -c "cases.$ext" -o cases.o
        "$host" -fopenmp -Wl,--wrap=GOMP_target_ext,--wrap=omp_aligned_alloc,--wrap=omp_free cases.o audit.o -o check
        timeout 10s ./check
    done
    reject() {
        cat >"bad.$ext" <<END
typedef struct Bad {int n; double **p;} Bad;
#pragma omp declare mapper(Bad v) map(v) map(iterator($1), tofrom:v.p[i][0:v.n])
void run(Bad b) {
    #pragma omp target
    { b.p[0][0]=1; }
}
END
        if "$c" "$std" -fopenmp -c "bad.$ext" -o bad.o 2>err; then exit 1; fi
        grep -Fq "$2" err || { cat err; exit 1; }
    }
    reject 'v=0:1' 'iterator hides the mapper variable'
    reject 'i=0:2' 'requires an inline array of pointers'
done
echo 'native OpenMP mapper iterator tests passed'
