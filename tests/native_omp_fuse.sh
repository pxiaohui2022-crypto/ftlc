#!/bin/sh
# An ignored pragma produces the right final arrays for independent loops.
# Verify the order of *logical iterations* as well as the values and tails.
set -eu
cc=$(realpath "$1")
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
cd "$d"
export OMP_DYNAMIC=false OMP_NUM_THREADS=3 OMP_WAIT_POLICY=passive FTLC_VERIFY_IR=1
cat > order.c <<'EOF'
#include <omp.h>
static int run(int n, int m) {
  int a[160]={0}, k=0, x=-4, y=-5;
  #pragma omp fuse looprange(1+1,2), apply(fused : unroll partial(3))
  {
    for (int j=0; j<3; ++j) a[k++]=j;
    {
      for (x=2*n; x>=2; x-=2) {
        if(x==6) continue;
        a[k++]=x;
      }
      for (y=100; y<100+3*m; y+=3) a[k++]=y;
    }
    for (int j=0; j<3; ++j) a[k++]=200+j;
  }
  int p=0;
  for(int j=0;j<3;++j) if(a[p++]!=j)return 1;
  for(int j=0;j<n||j<m;++j) {
    if(j<n && n-j!=3 && a[p++]!=2*(n-j))return 2;
    if(j<m && a[p++]!=100+j*3)return 3;
  }
  for(int j=0;j<3;++j) if(a[p++]!=200+j)return 4;
  if(x!=0 || y!=100+3*m || p!=k)return 5;
  return 0;
}
int main(void){
  for(int n=0;n<34;++n) for(int m=0;m<34;++m) if(run(n,m))return 1;
  int a[24]={0}, k=0, j=-1;
  #pragma omp fuse
  {
    for (j=10;j>5;--j) a[k++]=j;
    for (j=20;j<23;++j) a[k++]=j;
    for (unsigned short j=0;j<2;++j) a[k++]=30+j;
    for (j=49;j<3;++j) a[k++]=j;
  }
  int expect[]={10,20,30,9,21,31,8,22,7,6};
  if(k!=10 || j!=49)return 2;
  for(int i=0;i<10;i++)if(a[i]!=expect[i])return 3;
  k=0;
  #pragma omp fuse apply(fused: unroll full)
  {
    for(int i=0;i<5;++i)a[k++]=i;
    for(int i=0;i<5;++i)a[k++]=i+100;
  }
  for(int i=0;i<5;i++)if(a[2*i]!=i||a[2*i+1]!=i+100)return 4;
  int total=0;
  #pragma omp parallel num_threads(3) reduction(+:total)
  {
    int b[17], p=0;
    #pragma omp fuse apply(tile sizes(4))
    {
      for(int i=0;i<9;++i)b[p++]=i;
      for(int i=0;i<8;++i)b[p++]=i+50;
    }
    for(int i=0;i<17;++i) if(b[i]==i/2+50*(i%2)) ++total;
  }
  return total!=51;
}
EOF
cat > life.cpp <<'EOF'
struct Guard {int* n; ~Guard(){++*n;}};
int main(){
  int a[5]={1,2,3,4,5}, b[10]={}, k=0, d=0;
  int* p=a;
  #pragma omp fuse apply(unroll)
  {
    for(p=a; p<a+5; ++p) {Guard g{&d}; b[k++]=*p;}
    for(auto i=0; i!=4; ++i) b[k++]=d+100;
  }
  if(k!=9 || d!=5 || p!=a+5)return 1;
  for(int i=0;i<4;++i)if(b[2*i]!=i+1 || b[2*i+1]!=101+i)return 2;
  return b[8]!=5;
}
EOF
for opt in -O0 -O3; do
  "$cc" -fopenmp -std=c17 "$opt" order.c -o order
  ./order
  "$cc" -fopenmp -std=c++23 "$opt" life.cpp -o life
  ./life
done
reject() {
  printf 'void f(int n){\n#pragma omp fuse %s\n{%s}\n}\n' "$1" "$2" > bad.c
  if "$cc" -std=c17 -fopenmp -fsyntax-only bad.c >out 2>&1; then
    echo "accepted invalid fuse $1 $2" >&2
    exit 1
  fi
  grep -q 'error:' out
}
pair='for(int i=0;i<n;i++); for(int j=0;j<n;j++);'
reject 'looprange(0,2)' "$pair"
reject 'looprange(2,2)' "$pair"
reject 'looprange(1,0)' "$pair"
reject 'looprange(1,2) looprange(1,1)' "$pair"
reject 'apply(fused(2):unroll)' "$pair"
reject 'apply(grid:unroll)' "$pair"
reject 'apply(unroll partial(0))' "$pair"
reject 'apply(unroll full)' "$pair"
reject '' 'for(int i=0;i<n;i++)break; for(int j=0;j<n;j++);'
reject '' 'for(int i=0;i<n;i++); n++; for(int j=0;j<n;j++);'
reject '' ''
