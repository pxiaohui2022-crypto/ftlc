#!/bin/sh
# Check the task packet copies both initial values and the step. Deferred
# tasks must not read the encountering task's subsequently changed step.
set -eu
c=$(realpath "$1")
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
cd "$d"
export FTLC_VERIFY_IR=1 OMP_DYNAMIC=false OMP_WAIT_POLICY=passive
cat >tasks.c <<'EOF'
#include <omp.h>
#pragma omp declare induction(bias: int) collector(omp_step*omp_idx) inductor(omp_var+=omp_step*3)
int main(void){
 int a[65]={},x=2,y=7;
 #pragma omp parallel
 #pragma omp single
 {
 #pragma omp taskloop grainsize(3) shared(a) induction(strict,step(5),+:x) induction(step(2),bias:y)
 for(int i=0;i<65;i++){
   a[i]=x+y;
   y+=6;
   if(i==64)continue;
 }
 }
 for(int i=0;i<65;i++)if(a[i]!=9+11*i)return 1;
 if(x!=327||y!=397)return 2;
 int r=3;
 #pragma omp parallel masked taskloop simd default(none) shared(a) num_tasks(5) induction(step(2),*:r)
 for(int i=0;i<10;i++){a[i]=r; r*=2;}
 if(r!=3072)return 3;
 for(int i=0;i<10;i++)if(a[i]!=(3<<i))return 4;
 int z=7;
 #pragma omp parallel
 #pragma omp single
 {
   int delta=-3;
   #pragma omp taskloop nogroup grainsize(2) shared(a) induction(strict,step(delta),+:z)
   for(int i=0;i<40;i++)a[i]=z;
   delta=0;
   #pragma omp taskwait
 }
 if(z!=-113)return 5;
 for(int i=0;i<40;i++)if(a[i]!=7-3*i)return 6;
 return 0;
}
EOF
cp tasks.c tasks.cpp
for lang in c cpp; do
  if test "$lang" = c;then std=c17;else std=c++23;fi
  for opt in -O0 -O3;do
    "$c" -std="$std" "$opt" -fopenmp tasks."$lang" -o run
    for t in 1 2 4;do OMP_NUM_THREADS=$t ./run;done
  done
done
cat >bad.c <<'EOF'
void f(void) {
 int x=2;
 #pragma omp taskloop shared(x) induction(step(3),+:x)
 for(int i=0;i<7;++i)x+=3;
}
EOF
if "$c" -fopenmp -std=c17 -fsyntax-only bad.c >err 2>&1;then exit 1;fi
grep -q OpenMP err
