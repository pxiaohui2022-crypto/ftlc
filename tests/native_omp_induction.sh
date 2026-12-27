#!/bin/sh
# Compare the value at every ordinal, including discontiguous worksharing
# chunks, to closed forms independent of team scheduling and iteration stride.
set -eu
c=$(realpath "$1")
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
cd "$d"
export FTLC_VERIFY_IR=1 OMP_DYNAMIC=false OMP_WAIT_POLICY=passive
cat >iterations.c <<'EOF'
#include <omp.h>
static int integers(void){
 int x=1, y=19, s=-3,v=3;
 int a[20]={}, b[20]={}, c[20]={};
 #pragma omp parallel for collapse(2) schedule(dynamic,2) induction(step(s),strict,+:x,y) induction(step(2),*:v) default(none) shared(a,b,c)
 for(int i=0;i<4;++i)for(int j=0;j<5;j++){
   int k=i*5+j;a[k]=x;b[k]=y;c[k]=v;
   v*=2;
   if(k==19)continue;
 }
 if(x!=-59||y!=-41||v!=3145728)return 1;
 for(int k=0;k<20;k++)if(a[k]!=1-3*k||b[k]!=19-3*k||c[k]!=(3<<k))return 2;
 int count=0;
 #pragma omp parallel reduction(+:count)
 {
 #pragma omp for schedule(static,1) induction(step(7),+:x)
 for(int i=0;i<23;i++){ if(x!=-59+7*i)++count; x+=7; }
 }
 if(x!=102||count)return 3;
 return 0;
}
static int floating(void){
 double x=0.5,step=1.5, y=12.5;
 double a[7],b[7];
 #pragma omp parallel for schedule(static,2) induction(step(step), * : x) induction(strict, step(-3), +: y)
 for(int i=0;i<7;++i){a[i]=x; x*=step; b[i]=y;}
 double r=0.5;
 for(int i=0;i<7;++i){if(a[i]!=r||b[i]!=12.5-3*i)return 1;r*=step;}
 return x!=r||y!=12.5-3*7;
}
int main(void){
 if(integers())return 1;
 if(floating())return 2;
 unsigned long long q=1,b[35];
 #pragma omp simd induction(step(3),*:q)
 for(int i=0;i<35;i++) {b[i]=q;q*=3;}
 unsigned long long exact=1;
 for(int i=0;i<35;i++){if(b[i]!=exact)return 3;exact*=3;}
 if(q!=exact)return 4;
 int v=5,a[19];
 #pragma omp target parallel for map(from:a[:19]) induction(step(-1),*:v)
 for(int i=18;i>=0;--i){a[i]=v;v=-v;}
 if(v!=-5)return 5;
 for(int i=0;i<19;i++)if(a[i]!=(i%2?-5:5))return 6;
 #pragma omp parallel for induction(step(3),+:v)
 for(int i=0;i<0;i++)v+=3;
 return v!=-5;
}
EOF
cp iterations.c iterations.cpp
for opt in -O0 -O3;do
 for lang in c cpp;do
    if test "$lang" = c;then std=c17;else std=c++23;fi
    "$c" -std="$std" -fopenmp "$opt" iterations."$lang" -lm -o run
    for t in 1 2 4;do OMP_NUM_THREADS=$t ./run;done
 done
done
for clause in 'induction(+:v)' 'induction(step(2),-:v)' 'induction(strict,relaxed,step(2),+:v)' \
              'induction(step(2),unknown:v)' 'induction(step(2),*:v,v)' \
              'induction(step(2),+:v) lastprivate(v)' 'induction(step(2),+:i)'; do
 cat >bad.c <<EOF
void f(void){
    int v=1, i;
    #pragma omp parallel for $clause
    for(i=0;i<3;i++)v++;
}
EOF
 if "$c" -std=c17 -fopenmp -fsyntax-only bad.c >err 2>&1;then exit 1;fi
 grep -q OpenMP err
done
