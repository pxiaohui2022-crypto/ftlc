#!/bin/sh
# Keep intervening code at the right lexical depth and linear values
# indexed by the global iteration even with discontiguous chunks.
set -eu
export LC_ALL=C OMP_DYNAMIC=false OMP_WAIT_POLICY=passive OMP_TARGET_OFFLOAD=DISABLED
c=$(realpath "$1")
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
cd "$d"
cat >body.c <<'EOF'
#include <omp.h>
static int test(int n,int step) {
    int a[216]={0},x=19;
    #pragma omp parallel for schedule(dynamic,3) linear(x:step)
    for (int i=0;i<n;i++) {
        a[i]=x;
        x+=step;
        if (i==n-1) continue;
    }
    if (x!=19+n*step) return 1;
    for (int i=0;i<n;i++) if (a[i]!=19+i*step) return 2;
    int* p=a;
    #pragma omp parallel
    {
        #pragma omp for schedule(static,1) linear(p)
        for (int i=0;i<n;++i) {
            *p=i*3;
            p++;
        }
    }
    if (p!=a+n) return 3;
    for (int i=0;i<n;i++) if (a[i]!=3*i) return 4;
    return 0;
}
int main(void) {
    if(test(0,2) || test(1,-7) || test(73,3) || test(197,-1)) return 1;
    int data[6][7][5]={0},before=0,after=0,inside=0;
    #pragma omp parallel for collapse(2*2-1) schedule(dynamic,3) reduction(+:before,after,inside)
    for(int i=5;i>=0;--i) {
        int local=100*i;
        ++before;
        {
            for(int j=0;j<7;++j) {
                int t=local+10*j;
                for(int k=0;k<5;++k) {
                    data[i][j][k]=t+k;
                    ++inside;
                }
            }
        }
        ++after;
    }
    if(before!=after || before<6 || before>210 || inside!=210) return 2;
    for(int i=0;i<6;i++) for(int j=0;j<7;j++) for(int k=0;k<5;k++)
        if(data[i][j][k]!=100*i+10*j+k) return 3;
    int j=0;
    #pragma omp for collapse(2)
    for(int i=0;i<4;i++) {
        for(int j=0;j<5;j++){if(j==4)continue;}
        ++j;
    }
    if(j!=16)return 4;
    int val=1,a[32];
    #pragma omp target parallel for linear(val:2) map(from:a[0:32])
    for (int i=0;i<32;++i) {val+=2;a[i]=val;}
    for (int i=0;i<32;++i) if(a[i]!=3+2*i)return 5;
    return 0;
}
EOF
cp body.c body.cpp
for lang in c cpp; do
    if test "$lang" = c; then std=c17; ref=${CC:-gcc}; else std=c++23;ref=${CXX:-g++}; fi
    for opt in -O0 -O3; do
        "$c" -fopenmp -std="$std" "$opt" body."$lang" -o run
        for t in 1 2 4;do OMP_NUM_THREADS=$t ./run;done
    done
    if test "${CHECK_NESTED_REFERENCE:-0}" = 1;then
        "$ref" -fopenmp -std="$std" -O2 body."$lang" -o host
        OMP_NUM_THREADS=3 ./host
    fi
done
for code in 'break;' 'while(0){}' 'if(i)' 'if(i){for(int z=0;z<3;z++){} }';do
    cat >bad.c <<EOF
void f(void){
    #pragma omp parallel for collapse(2)
    for(int i=0;i<3;i++){$code for(int j=0;j<4;j++){}}
}
EOF
    if "$c" -fopenmp -c bad.c -o bad.o >err 2>&1;then exit 1;fi
    grep -q OpenMP err
done
