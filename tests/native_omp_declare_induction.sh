#!/bin/sh
# Scope resolution and paired value/step types for named OpenMP induction.
set -eu
c=$(realpath "$1")
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
cd "$d"
export FTLC_VERIFY_IR=1 OMP_DYNAMIC=false OMP_WAIT_POLICY=passive
cat >custom.c <<'EOF'
#pragma omp declare induction(sum2 : int, (long, int)) inductor(omp_var += 2*omp_step) collector(omp_idx * omp_step)
static int check(void){
 int v=3,a[21];
 long w=7;
 #pragma omp parallel for schedule(dynamic,2) induction(step(-2),strict,sum2:v,w)
 for(int i=0;i<21;++i){a[i]=v+w;}
 for(int i=0;i<21;i++)if(a[i]!=10-8*i)return 1;
 if(v!=-81||w!=-77)return 2;
 #pragma omp declare_induction(sq : int) inductor(omp_var *= omp_step) collector(1<<omp_idx)
 int x=3;
 #pragma omp simd induction(step(2),sq:x)
 for(int j=0;j<8;++j){a[j]=x;x*=2;}
 for(int i=0;i<8;i++)if(a[i]!=(3<<i))return 3;
 return x!=768;
}
typedef struct Val {int x;} Val;
#pragma omp declare_induction(delta:(Val,int)) collector(omp_step*omp_idx) inductor(omp_var.x+=omp_step*3)
int main(void){
 if(check())return 3;
 Val x={5}; int a[19];
 #pragma omp parallel for schedule(guided) induction(strict,step(-2),delta:x)
 for(int i=0;i<19;i++){a[i]=x.x;x.x=0;}
 for(int i=0;i<19;i++)if(a[i]!=5-i*6)return 1;
 return x.x!=5-19*6;
}
EOF
cp custom.c custom.cpp
for lang in c cpp; do
  if test "$lang" = c;then std=c17;else std=c++23;fi
  for opt in -O0 -O3;do
    "$c" -std="$std" "$opt" -fopenmp custom."$lang" -o run
    for t in 1 2 4;do OMP_NUM_THREADS=$t ./run;done
  done
  reject(){
    cat >bad."$lang" <<EOF
int other=1;
int main(void){
  int x=3;
  $1
  #pragma omp parallel for induction(step(2), foo : x)
  for(int i=0;i<4;++i)x+=2;
  return 0;
}
EOF
    if "$c" -std="$std" -fopenmp -fsyntax-only bad."$lang" >err 2>&1;then exit 1;fi
    grep -q 'error:' err
  }
  reject '#pragma declare induction(foo:int) inductor(omp_var+=omp_step) collector(omp_idx*omp_step)'
  reject '#pragma omp declare_induction(foo:int) inductor(omp_var+=omp_step)'
  reject '#pragma omp declare_induction(foo:int) inductor(omp_var+=omp_step) collector(omp_idx*omp_var)'
  reject '#pragma omp declare_induction(foo:int) inductor(omp_var+=omp_step+other) collector(omp_idx*omp_step)'
  reject '#pragma omp declare_induction(foo:int,int) inductor(omp_var+=omp_step) collector(omp_idx*omp_step)'
  reject '#pragma omp declare_induction(foo:(int,long)) inductor(omp_var+=omp_step) collector(omp_idx*omp_step)'
  reject '{
  #pragma omp declare_induction(foo:int) inductor(omp_var+=omp_step) collector(omp_idx*omp_step)
  }'
done
