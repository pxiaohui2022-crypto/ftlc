#!/bin/sh
# For n=25, chunks of 2, and three teams, team zero owns the last
# iteration. All other teams must still see the original input value.
set -eu
c=$(realpath "$1")
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
cd "$d"
export FTLC_VERIFY_IR=1 OMP_DYNAMIC=false OMP_WAIT_POLICY=passive OMP_TARGET_OFFLOAD=DISABLED
cat >league.c <<'EOF'
#include <omp.h>
int main(void) {
    int x=1,y=5,a[25]={0},b[25]={0},teams[25]={0};
    #pragma omp teams distribute parallel for dist_schedule(static,2) num_teams(3) induction(step(2),+:x) linear(y:-2)
    for(int i=0;i<25;i++){
        a[i]=x; b[i]=y;
        teams[i]=omp_get_team_num();
        x+=2; y-=2;
    }
    for(int i=0;i<25;i++)if(a[i]!=1+2*i || b[i]!=5-2*i || teams[i]!=(i/2)%3)return 1;
    if(x!=51||y!=-45)return 2;
    #pragma omp target teams distribute num_teams(3) default(none) shared(a) map(from:a[:25]) dist_schedule(static,2) induction(step(2),+:x)
    for(int i=0;i<25;i++){a[i]=x;x+=2;}
    for(int i=0;i<25;i++)if(a[i]!=51+2*i)return 3;
    return x!=101;
}
EOF
cp league.c league.cpp
for lang in c cpp; do
  if test "$lang" = c;then std=c17;else std=c++23;fi
  for opt in -O0 -O3;do
    "$c" -std="$std" "$opt" -fopenmp league."$lang" -o run
    for t in 1 3;do OMP_NUM_THREADS=$t ./run;done
  done
done
