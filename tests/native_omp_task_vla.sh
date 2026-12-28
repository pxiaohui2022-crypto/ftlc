#!/bin/sh
# Deferred children outlive their submitter. Each task and taskloop
# chunk owns the data and frozen bounds of its firstprivate arrays.
set -eu
ulimit -c 0
c=$(realpath "$1")
cc=${CC:-gcc}
cxx=${CXX:-g++}
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
cd "$d"
export FTLC_NOCACHE=1 OMP_THREAD_LIMIT=4 OMP_WAIT_POLICY=PASSIVE OMP_DYNAMIC=FALSE
cat >run.c <<'C'
#include <omp.h>
static int check(int *out, int n, int m, int defer) {
#ifdef __cplusplus
    alignas(128) int x[n];
#else
    _Alignas(128) int x[n];
#endif
    int a[n][m];
    for (int i=0; i<n; i++) {
        x[i]=10+i;
        for (int j=0; j<m; j++) a[i][j]=100*i+j;
    }
    #pragma omp task if(defer) default(none) firstprivate(x,a,out,n,m)
    {
        if ((unsigned long)x%128 || sizeof(a)!=sizeof(int)*n*m || sizeof(a[1])!=sizeof(int)*m || sizeof(x)!=sizeof(int)*n)
            __builtin_abort();
        out[0]=x[n-1]+a[n-1][m-1];
        x[1]=77;
        a[1][0]=-10;
        #pragma omp task firstprivate(x,a,out)
        { out[1]=x[1]+a[1][0]; }
    }
    if (x[1]!=11 || a[1][0]!=100) return 1;
    x[n-1]=a[n-1][m-1]=0;
    return 0;
}
static int chunks(int n,int defer) {
    int arr[n], result[13]={0};
    arr[0]=8;
    #pragma omp taskloop if(defer) firstprivate(arr) shared(result) grainsize(1)
    for (int k=0; k<13; k++) result[k]=++arr[0];
    for (int i=0; i<13; i++) if (result[i]!=9) return 1;
    return arr[0]!=8;
}
static void detached(int n, int *out) {
    int x[n];
    x[2]=13;
    omp_event_handle_t ev;
    #pragma omp task firstprivate(x,out) detach(ev)
    {
        out[0]=x[2];
        omp_fulfill_event(ev);
    }
    x[2]=0;
}
int main(void) {
    int seq[3]={0},par[3]={0};
    if(check(seq,3,5,0)||chunks(3,0)) return 1;
    detached(5,seq+2);
    #pragma omp taskwait
    if (seq[0]!=216 || seq[1]!=67 || seq[2]!=13) return 2;
    #pragma omp parallel num_threads(3)
    #pragma omp single
    {
        if (check(par,5,6,1)||chunks(9,1)) __builtin_abort();
        detached(5,par+2);
    }
    return par[0]!=419 || par[1]!=67 || par[2]!=13;
}
C
cat >mix.cpp <<'CPP'
struct Tag {
    static int live;
    int val;
    Tag(int n):val(n) {
        #pragma omp atomic
        ++live;
    }
    Tag(const Tag& t):val(t.val) {
        #pragma omp atomic
        ++live;
    }
    ~Tag() {
        #pragma omp atomic
        --live;
    }
};
int Tag::live;
static void run(int n, int *out) {
    Tag t(7);
    int a[n];
    a[n-1]=13;
    #pragma omp task firstprivate(t,a)
    { out[0]=a[n-1]+t.val; }
    #pragma omp taskloop firstprivate(a,t) grainsize(1)
    for(int i=0;i<8;i++) out[i+1]=++a[n-1]+t.val;
    #pragma omp task
    { out[9]=a[n-1]+t.val; }
    a[n-1]=0;
}
int main() {
    int out[10]={};
    #pragma omp parallel num_threads(3)
    #pragma omp single
    run(6,out);
    if (Tag::live || out[0]!=20 || out[9]!=20) return 1;
    for (int k=1;k<9;++k) if (out[k]!=21) return 2;
}
CPP
cp run.c run.cpp
for opt in -O0 -O3; do
    "$cc" -std=gnu17 "$opt" -fopenmp run.c -o ref
    timeout 12 ./ref
    "$c" -std=gnu17 "$opt" -fopenmp run.c -o app
    timeout 12 ./app
    "$c" --native-link -std=gnu++23 "$opt" -fopenmp run.cpp -o app
    timeout 12 ./app
    for src in run.cpp mix.cpp; do
        "$cxx" -std=gnu++23 "$opt" -fopenmp "$src" -o ref
        timeout 12 ./ref
        "$c" -std=gnu++23 -fnative-cxx "$opt" -fopenmp "$src" -o app
        timeout 12 ./app
    done
done
