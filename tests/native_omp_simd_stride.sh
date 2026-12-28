#!/bin/sh
set -eu
ulimit -c 0
c=$(realpath "$1")
host=${CXX:-g++}
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
cd "$d"
export OMP_DYNAMIC=false OMP_WAIT_POLICY=passive OMP_NUM_THREADS=3
cat > stride.cpp <<'EOF'
extern "C" double even(const double* a,int n) {
    double s=0;
    #pragma omp simd reduction(+:s)
    for (int i=0;i<n;i+=2) s+=a[i];
    return s;
}
extern "C" double odd(const double* a,int n) {
    double s=0;
    #pragma omp simd reduction(+:s)
    for (int i=1;i<n;i+=2) s+=a[i];
    return s;
}
extern "C" double back(const double* a,int n) {
    double s=0;
    #pragma omp simd reduction(+:s)
    for (int i=n-1;i>=0;i-=2) s+=a[i];
    return s;
}
extern "C" float backf(const float* a,int n) {
    float s=0;
    #pragma omp simd reduction(+:s)
    for (int i=n-1;i>=0;i-=2) s+=a[i];
    return s;
}
extern "C" double pair_dot(const double* a,const double* b,int n) {
    double s=0;
    #pragma omp simd reduction(+:s)
    for (int i=0;i<n;i+=2) s+=a[i]*b[i];
    return s;
}
extern "C" double reverse_sum(const double* a,int n) {
    double s=0;
    #pragma omp simd reduction(+:s)
    for (int i=n-1;i>=0;--i) s+=a[i];
    return s;
}
extern "C" double descending(const double* a,const double* b,int n) {
    double s=3;
    #pragma omp simd reduction(+:s)
    for (int i=n;i>0;--i) s+=a[i-1]*b[i-1];
    return s;
}
extern "C" float descendingf(const float* a,int n) {
    float s=1;
    #pragma omp simd reduction(+:s)
    for (int i=n;i>0;--i) s+=a[i-1];
    return s;
}
extern "C" double opposed(const double* a,const double* b,int n) {
    double s=0;
    #pragma omp simd reduction(+:s)
    for (int i=n;i>0;--i) s+=a[i-1]*b[n-i];
    return s;
}
extern "C" double ordered_sum(const double* a,int n) {
    double s=0;
    for (int i=n;i>0;--i) s+=a[i-1];
    return s;
}
extern "C" double walk(const double* a,int n) {
    double s=0;
    #pragma omp simd reduction(+:s)
    for (const double* p=a;p<a+n;++p) s+=*p;
    return s;
}
extern "C" double scaled(const double* a,int n) {
    double s=0;
    #pragma omp simd reduction(+:s)
    for (int i=0;i<n;++i) s+=a[i*2];
    return s;
}
extern "C" double different(const double* a,const double* b,int n) {
    double s=0;
    #pragma omp simd reduction(+:s)
    for (int i=0;i<n;++i) s+=a[i*2]*b[i];
    return s;
}
extern "C" double team(const double* a,int n) {
    double s=0;
    #pragma omp parallel for simd schedule(static) reduction(+:s)
    for (int i=0;i<n;i+=2) s+=a[i];
    return s;
}
EOF
cat > check.cpp <<'EOF'
#include <sys/mman.h>
#include <unistd.h>
#include <cmath>
extern "C" {
double even(const double*,int);
double odd(const double*,int);
double back(const double*,int);
float backf(const float*,int);
double pair_dot(const double*,const double*,int);
double reverse_sum(const double*,int);
double descending(const double*,const double*,int);
float descendingf(const float*,int);
double opposed(const double*,const double*,int);
double ordered_sum(const double*,int);
double walk(const double*,int);
double scaled(const double*,int);
double different(const double*,const double*,int);
double team(const double*,int);
}
int main() {
    long page=sysconf(_SC_PAGESIZE);
    if (page<4096) return 1;
    char* pages=(char*)mmap(nullptr,5*page,PROT_NONE,MAP_PRIVATE|MAP_ANONYMOUS,-1,0);
    if (pages==MAP_FAILED || mprotect(pages+page,page,PROT_READ|PROT_WRITE)
        || mprotect(pages+3*page,page,PROT_READ|PROT_WRITE)) return 2;
    // Flush with each guard page in turn, including odd lengths. The first
    // out-of-range element of a full vector must never be loaded.
    for (int end=0;end<2;++end) for (int n=0;n<=481;++n) {
        double* a=(double*)(pages+page)+(end?page/sizeof(double)-n:0);
        float* x=(float*)(pages+3*page)+(end?page/sizeof(float)-n:0);
        double b[512];
        int all=0,e=0,o=0,dot=0,mix=0;
        for (int i=0;i<n;++i) {
            int value=(i*77+15)%127-64;
            a[i]=x[i]=value;
            b[i]=(i*93+7)%99-50;
            all+=value;
            if (i&1) o+=value;
            else {
                e+=value;
                dot+=value*b[i];
                mix+=value*b[i/2];
            }
        }
        if (even(a,n)!=e || odd(a,n)!=o || team(a,n)!=e) return 3;
        if (back(a,n)!=(n%2?e:o) || backf(x,n)!=(n%2?e:o)) return 4;
        if (reverse_sum(a,n)!=all || walk(a,n)!=all) return 5;
        double prod=3, cross=0;
        for (int i=0;i<n;++i) {
            prod+=a[i]*b[i];
            cross+=a[i]*b[n-1-i];
        }
        if (descending(a,b,n)!=prod || descendingf(x,n)!=all+1 || opposed(a,b,n)!=cross) return 8;
        if (scaled(a,(n+1)/2)!=e || pair_dot(a,b,n)!=dot || different(a,b,(n+1)/2)!=mix) return 6;
        for (int i=1;i<n;i+=2) a[i]=NAN;
        if (even(a,n)!=e || pair_dot(a,b,n)!=dot) return 7;
        for (int i=0;i<n;++i) a[i]=i%3==0 ? 1.0 : i%3==1 ? 1E30 : -1E30;
        double strict=0;
        for (int i=n;i>0;--i) strict+=a[i-1];
        if (ordered_sum(a,n)!=strict) return 9;
    }
    return munmap(pages,5*page)!=0;
}
EOF
for mode in -fopenmp -fopenmp-simd; do
    "$c" --native-link "$mode" -std=c++23 -march=x86-64-v3 -ffp-contract=off -O3 -c stride.cpp -o stride.o
    for name in even odd back backf pair_dot reverse_sum descending descendingf walk scaled; do
        objdump -d --disassemble="$name" stride.o >asm
        grep -Eq 'vaddp[sd].*%ymm' asm || { echo "scalar reduction in $name"; exit 1; }
    done
    if grep -qw avx2 /proc/cpuinfo; then
        "$host" -O0 "$mode" check.cpp stride.o -o check
        ./check
    fi
done
echo 'native OpenMP SIMD stride checks passed'
