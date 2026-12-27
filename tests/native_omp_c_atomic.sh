#!/bin/sh
set -eu
ulimit -c 0
c=$(realpath "$1")
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
cd "$d"
export OMP_DYNAMIC=false OMP_WAIT_POLICY=passive OMP_NUM_THREADS=4
cat > atomic.c <<'SRC'
#include <omp.h>
#include <stdio.h>
int main(void){
 int n=0,mask=0,best=-1,hit[4096]={0}; double sum=0;
 #pragma omp parallel for num_threads(4) schedule(dynamic,8)
 for (int i=0;i<4096;i++){
    int ix;
    #pragma omp atomic capture
    ix=n++;
    hit[ix]=i+1;
    #pragma omp atomic
    sum+=0.25;
    #pragma omp atomic compare
    if(best<i) { best=i; }
    #pragma omp atomic
    mask |= 1<<(i%8);
 }
 int count; double s;
 #pragma omp atomic read acquire
 s=sum;
 #pragma omp atomic read
 count=n;
 #pragma omp atomic write release
 sum=5;
 int k=0; for(int i=0;i<4096;i++) k+=hit[i];
 if(k!=4096*4097/2||s!=1024||sum!=5||count!=4096||best!=4095||mask!=255) return 1;
 double f=0;
 #pragma omp atomic compare
 if (sum==5.0) {sum=3.5;}
 #pragma omp atomic capture
 {f=sum;sum*=3.0;}
 int *p=hit;
 #pragma omp atomic
 ++p;
 if(f!=3.5||sum!=10.5||p!=hit+1) return 2;
 printf("%d %d %.1f %d %d\n",n,mask,s,k,best);
 return 0;
}
SRC
for opt in -O0 -O3; do
    "${CC:-gcc}" -std=c17 -fopenmp "$opt" atomic.c -o reference
    "$c" -std=c17 -fopenmp "$opt" atomic.c -o native
    ./reference >ref
    ./native >out
    cmp ref out
done
