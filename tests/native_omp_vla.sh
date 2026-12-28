#!/bin/sh
# VLA bounds, private storage and host allocation lifetime in native C.
set -eu
ulimit -c 0
c=$(realpath "$1")
host=${CC:-gcc}
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
cd "$d"
export OMP_NUM_THREADS=4 OMP_DYNAMIC=false OMP_WAIT_POLICY=passive FTLC_NOCACHE=1
cat >kernel.c <<'EOF'
#include <omp.h>
int rows(int n, int m, int a[n][m]) {
    #pragma omp parallel for collapse(2)
    for (int i=0;i<n;++i) for (int j=0;j<m;++j) a[i][j]=i*m+j;
    for (int i=0;i<n;++i) for (int j=0;j<m;++j)
        if (a[i][j]!=i*m+j) return 1;
    return 0;
}
int run(int n,int m) {
    int a[n][m], total=0, sum=0;
    #pragma omp parallel for collapse(2) default(none) shared(a,n,m)
    for (int i=0;i<n;++i) for (int j=0;j<m;++j) a[i][j]=i+j;
    #pragma omp parallel num_threads(4) firstprivate(a) reduction(+:total,sum)
    {
        int id=omp_get_thread_num();
        a[id][id]+=10;
        _Alignas(64) double scratch[n+id];
        for (int i=0;i<n+id;++i) scratch[i]=i;
        if ((unsigned long)scratch%64==0) sum+=scratch[n+id-1];
        #pragma omp barrier
        for (int i=0;i<4;++i) total+=a[i][i];
    }
    if (total!=88 || sum!=4*(n-1)+6) return 1;
    for (int i=0;i<n;++i) for (int j=0;j<m;++j)
        if (a[i][j]!=i+j) return 2;
    #pragma omp parallel for lastprivate(a)
    for (int i=0;i<n;++i) {
        for (int j=0;j<m;++j) a[0][j]=i+j;
    }
    for (int j=0;j<m;++j) if (a[0][j]!=n-1+j) return 3;
    return rows(n,m,a);
}
int early(int n) {
    int a[n++];
    if (n!=17 || sizeof(a)!=64) return 1;
    for (int i=0;i<n-1;++i) a[i]=i;
    return a[15]!=15;
}
int frozen(int n,int m) {
    int a[n][m];
    ++m;
    // Sharing the array brings its original stride, without admitting
    // arbitrary references to n or m under default(none).
    #pragma omp parallel for collapse(2) default(none) shared(a)
    for (int i=0;i<5;++i) for (int j=0;j<7;++j) a[i][j]=100*i+j;
    for (int i=0;i<5;++i) for (int j=0;j<7;++j)
        if (a[i][j]!=100*i+j) return 1;
    #pragma omp parallel default(none) shared(a)
    #pragma omp single
    {
        #pragma omp task default(none) shared(a)
        { a[1][2]=42; }
    }
    return a[1][2]!=42;
}
long consume(long n,long m) {
    int a[n][m];
    a[0][0]=42;
    return sizeof(a)+a[0][0];
}
EOF
cat >main.c <<'EOF'
#include <stdlib.h>
int run(int,int),early(int),frozen(int,int);
long consume(long,long);
static int live, fail;
void* __real_malloc(size_t);
void* __real_aligned_alloc(size_t,size_t);
void __real_free(void*);
void* __wrap_malloc(size_t n) {
    if (fail) return NULL;
    __atomic_add_fetch(&live,1,__ATOMIC_RELAXED);
    return __real_malloc(n);
}
void* __wrap_aligned_alloc(size_t align,size_t n) {
    if (align!=64 || n%align) _Exit(72);
    __atomic_add_fetch(&live,1,__ATOMIC_RELAXED);
    return __real_aligned_alloc(align,n);
}
void __wrap_free(void* p) {
    if (p) __atomic_sub_fetch(&live,1,__ATOMIC_RELAXED);
    __real_free(p);
}
void __wrap_abort(void) { _Exit(86); }
int main(int argc,char** argv) {
    if (argc>1) {
        fail=argv[1][0]=='f';
        long n=fail?5:argv[1][0]=='z'?0:argv[1][0]=='n'?-1:1L<<49;
        return consume(n,1L<<17)==0;
    }
    for (int i=0;i<4;++i)
        if (run(19+i,7+i) || early(16) || frozen(6,9+i) || live) return 1;
    return consume(3,4)!=90 || live;
}
EOF
for o in -O0 -O3; do
    "$host" -fopenmp -std=c17 "$o" kernel.c main.c -Wl,--wrap=malloc,--wrap=aligned_alloc,--wrap=free,--wrap=abort -o ref
    timeout 10s ./ref
    "$c" -fopenmp -std=c17 "$o" -c kernel.c -o kernel.o
    nm -u kernel.o >symbols
    for name in malloc aligned_alloc free abort GOMP_parallel; do grep -q " U $name$" symbols; done
    "$host" -fopenmp -std=c17 "$o" kernel.o main.c -Wl,--wrap=malloc,--wrap=aligned_alloc,--wrap=free,--wrap=abort -o mixed
    timeout 10s ./mixed
    for fault in fail overflow zero negative; do
        result=0
        timeout 5s ./mixed "$fault" || result=$?
        test "$result" -eq 86
    done
done
cat >bad.c <<'EOF'
void bad(int n,int *p) {
    volatile int a[n];
    #pragma omp task firstprivate(a)
    { p[0]=a[0]; }
}
EOF
if "$c" -fopenmp -std=c17 -c bad.c -o bad.o 2>err; then exit 1; fi
grep -q 'unsupported OpenMP firstprivate type' err
cat >bad.c <<'EOF'
void bad(int n,int m) {
    int a[n][m];
    #pragma omp parallel for default(none) shared(a)
    for (int i=0;i<n;++i) a[i][0]=i;
}
EOF
if "$host" -fopenmp -std=c17 -c bad.c -o bad.o 2>err; then exit 1; fi
if "$c" -fopenmp -std=c17 -c bad.c -o bad.o 2>err; then exit 1; fi
grep -Eq "'n'.*(not captured|not specified)" err
echo 'native C OpenMP VLA tests passed'
