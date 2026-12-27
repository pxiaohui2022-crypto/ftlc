#!/bin/sh
set -eu
export LC_ALL=C OMP_NUM_THREADS=2 OMP_DYNAMIC=false OMP_WAIT_POLICY=passive
c=$(realpath "$1")
host=${CXX:-g++}
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
cd "$d"
cat >agg.cpp <<'EOF'
struct P{long x,y;}; struct Q{double x;long y;}; struct W{long x,y,z;};
extern P pair_of(int); extern Q mixed(int); extern W wide(int);
struct Guard {int id; ~Guard();};
extern "C" long run(int n) {
  Guard g{1};
  P p=pair_of(n);
  Q q=mixed(n);
  W r=wide(n);
  return 10000*p.x+1000*p.y+100*(long)q.x+10*q.y+r.x+r.y+r.z;
}
extern "C" long guarded(int n){
  try{Guard g{2}; P p=pair_of(n);return p.x*10+p.y;}catch(int v){return -v;}
}
EOF
cat >amain.cpp <<'EOF'
struct P{long x,y;}; struct Q{double x;long y;}; struct W{long x,y,z;};
static int d;
struct Guard{int id; ~Guard();}; Guard::~Guard(){d=10*d+id;}
P pair_of(int n){if(n==1)throw 1;return {1,2};}
Q mixed(int n){if(n==2)throw 2;return {3.,4};}
W wide(int n){if(n==3)throw 3;return {1,1,3};}
extern "C" long run(int),guarded(int);
int main(){if(run(0)!=12345)return 1;
 for(int n=1;n<=3;n++){try{run(n);return 2;}catch(int x){if(x!=n)return 3;}}
 if(guarded(1)!=-1||guarded(0)!=12)return 4;
 return d!=111122?5:0;}
EOF

for opt in -O0 -O3; do
    "$c" --native-link -std=c++23 -fnative-cxx "$opt" -c agg.cpp -o agg.o
    "$host" -std=c++23 "$opt" amain.cpp agg.o -o agg
    ./agg
done
