#!/bin/sh
# Check logical ordinals and reduction publication across task boundaries.
set -eu
c=$(realpath "$1")
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
cd "$d"
export OMP_DYNAMIC=false OMP_NUM_THREADS=4 OMP_THREAD_LIMIT=4 FTLC_NOCACHE=1
host=${CXX:-g++}
cc=${CC:-gcc}
cat > tasks.cpp <<'EOF'
#include <omp.h>

static int stride(void) {
    int a[110]={0}, sum=0, k=77, x=3, step=2;
    int *p=a+109;
    #pragma omp parallel num_threads(4) default(none) shared(a,sum,k,x,p,step)
    #pragma omp single
    {
        #pragma omp taskloop simd default(none) shared(a,step) grainsize(strict:4) linear(x:step(step)) linear(p:-1) reduction(+:sum) if(taskloop:1) if(simd:1) simdlen(4) safelen(8)
        for(k=202;k>0;k-=2) {
            int i=(202-k)/2;
            a[i]=x+((int)(p-a));
            x+=2;
            --p;
            sum+=k;
            if(k==2) continue;
        }
    }
    if(k!=0 || p!=a+8 || x!=205 || sum!=10302) return 1;
    for(int i=0;i<101;++i) if(a[i]!=112+i) return 2;
    return 0;
}

static int masked(void) {
    int a[80]={0}, x=5, j=91, k=99, last=3;
    #pragma omp parallel masked taskloop simd num_threads(3) filter(1) default(none) num_tasks(5) shared(a) linear(x:2) lastprivate(last) collapse(2) order(concurrent)
    for(j=0;j<9;++j)
        for(k=6;k>=0;--k) {
            int i=7*j+(6-k);
            a[i]=x;
            last=x;
            x+=2;
        }
    if(j!=9 || k!=-1 || x!=131 || last!=129) return 3;
    for(int i=0;i<63;++i) if(a[i]!=5+i*2) return 4;
    return 0;
}

static int ownership(void) {
    int a[101]={0}, j=96, k=111, x=4, sum=0, yes=1;
    #pragma omp parallel num_threads(3)
    #pragma omp single
    {
        #pragma omp taskloop simd firstprivate(j,x) linear(x:3) shared(a) grainsize(7) if(yes) reduction(+:sum)
        for(j=0;j<101;++j) {
            a[j]=x;
            x+=3;
            sum+=j;
        }
        #pragma omp taskloop simd shared(k,a) linear(k) if(taskloop:0) if(simd:0)
        for(k=0;k<101;++k) ++a[k];
    }
    if(j!=96 || k!=101 || x!=4 || sum!=5050) return 5;
    for(int i=0;i<101;++i) if(a[i]!=5+i*3) return 6;
    return 0;
}

static int mixed(void) {
    int a[121]={0}, sum=7, count=10, hi=-1, lo=128;
    double out[121];
    for(int i=0;i<121;++i) a[i]=i;
    for(int mode=0;mode<2;++mode){
        double dot=0.5;
        #pragma omp parallel num_threads(4)
        #pragma omp single
        {
            #pragma omp taskloop simd num_tasks(31) if(simd:mode) if(taskloop:1) shared(a,out) reduction(max:hi) reduction(+:sum,dot,count) reduction(min:lo)
            for(int i=0;i<121;++i){
                out[i] = a[i]*0.5;
                dot += a[i]*0.5;
                sum += a[i];
                count++;
                if (a[i]>hi) hi=a[i];
                if (a[i]<lo) lo=a[i];
            }
        }
        if (dot!=3630.5 || hi!=120 || lo!=0 || sum!=7+7260*(mode+1) || count!=10+121*(mode+1)) return 9;
        for(int i=0;i<121;++i) if(out[i]!=i*0.5) return 10;
    }
    return 0;
}

static double sum(const double* a,int n){
    double s = 1;
    #pragma omp parallel num_threads(3)
    #pragma omp single
    {
        #pragma omp taskloop simd grainsize(127) reduction(+:s) shared(a) simdlen(4)
        for (int i=0; i<n; ++i) s+=a[i];
    }
    return s;
}
static int tail(void) {
    double a[1031];
    for(int i=0;i<1031;++i) a[i]=0.5*i;
    for(int n=0;n<=1031;n+=13)
        if(sum(a,n)!=(1+0.25*n*(n-1))) return 1;
    return sum(a,1031)!=1+0.25*1031*1030;
}
int main(void) {
    return stride() || masked() || ownership() || mixed() || tail();
}
EOF
cp tasks.cpp tasks.c
for opt in -O0 -O3; do
    "$host" -fopenmp -std=c++23 "$opt" tasks.cpp -o reference
    "$c" --native-link -fopenmp -std=c++23 "$opt" tasks.cpp -o run
    timeout 10 ./reference
    timeout 10 ./run
    "$cc" -fopenmp -std=c17 "$opt" tasks.c -o reference
    "$c" -fopenmp -std=c17 "$opt" -c tasks.c -o tasks.o
    nm -u tasks.o | grep -q GOMP_taskloop_ull
    "$cc" -fopenmp tasks.o -o mixed
    timeout 10 ./reference
    timeout 10 ./mixed
done
# Isolate the SIMD reduction so unrelated vectorizable loops cannot satisfy
# the instruction check. Neither if(simd:0) nor safelen(1) permits this fold.
cat > sum.cpp <<'EOF'
extern "C" double sum(const double* a,int n){
    double s = 1;
    #pragma omp parallel num_threads(3)
    #pragma omp single
    {
        #pragma omp taskloop simd CLAUSE grainsize(127) reduction(+:s) shared(a)
        for (int i=0; i<n; ++i) s+=a[i];
    }
    return s;
}
EOF
for clause in '' 'if(simd:0)' 'safelen(1)'; do
    "$c" -std=c++23 -O3 -march=x86-64-v3 -ffp-contract=off -fopenmp --native-object "-DCLAUSE=$clause" sum.cpp -o sum.o
    objdump -d sum.o >asm
    if [ -z "$clause" ]; then
        grep -Eq 'vaddpd.*%ymm' asm
    elif grep -Eq 'vaddpd.*%ymm' asm; then
        exit 1
    fi
done
# With -fopenmp-simd only the SIMD constituent survives. In particular,
# taskloop if and num_tasks do not guard the vector loop or launch tasks.
cat > only.cpp <<'EOF'
extern "C" double sum(const double* a,int n){
    double s = 1;
    #pragma omp PREFIX simd num_tasks(3) if(taskloop:0) if(simd:1) shared(a) reduction(+:s)
    for (int i=0; i<n; ++i) s+=a[i];
    return s;
}
EOF
for prefix in 'taskloop' 'masked taskloop' 'master taskloop' 'parallel masked taskloop' 'parallel master taskloop'; do
    "$c" -std=c++23 -O3 -march=x86-64-v3 -ffp-contract=off -fopenmp-simd --native-object "-DPREFIX=$prefix" only.cpp -o only.o
    if nm -u only.o | grep -Eq 'GOMP_|omp_'; then exit 1; fi
    objdump -d only.o >asm
    grep -Eq 'vaddpd.*%ymm' asm
done
for clause in 'linear(x) private(x)' 'linear(x) lastprivate(x)' 'linear(x,x)' 'linear(x:0.5)' \
    'aligned(x:8)' 'aligned(a) aligned(a)' 'nontemporal(a,a)' 'simdlen(8) safelen(4)' \
    'if(1) if(simd:1)' 'if(simd:1) if(1)' 'if(parallel:1)' \
    'default(none) shared(a) linear(x:step(n))' 'default(none) shared(a,x) if(n)'; do
    cat > bad.cpp <<EOF
extern "C" void f(int n,int* a) {
    int x=0;
    #pragma omp taskloop simd $clause
    for(int i=0;i<n;++i) a[i]=++x;
}
EOF
    if "$host" -std=c++23 -fopenmp -c bad.cpp -o bad.o 2>gcc.err; then exit 1; fi
    if "$c" --native-object -std=c++23 -fopenmp bad.cpp -o bad.o 2>err; then exit 1; fi
    grep -Eq 'OpenMP|not captured' err
done
echo 'native OpenMP taskloop SIMD tests passed'
