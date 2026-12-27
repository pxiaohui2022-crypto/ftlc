#!/bin/sh
# Check references, worker distribution, independent collapse axes, temporaries
# and structured bindings using a real C++ range declaration on every point.
set -eu
c=$(realpath "$1")
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
cd "$d"
export OMP_DYNAMIC=false OMP_WAIT_POLICY=passive FTLC_VERIFY_IR=1
cat >ranges.cpp <<'EOF'
#include <vector>
#include <array>
#include <omp.h>
namespace user {
struct View { int* begin_; int* end_;};
inline int* begin(View& a) {return a.begin_;}
inline int* end(View& a) {return a.end_;}
}
struct Pair {int x,y;};
int main(){
  int a[103]={}, t=0, nt=0;
  #pragma omp parallel for default(none) shared(a) schedule(static,1) reduction(+:t) reduction(max:nt)
  for(int& x:a) {
    x=1+(&x-a);t+=x;
    nt=omp_get_num_threads();
  }
  if(t!=5356||nt!=omp_get_max_threads())return 1;
  std::vector<int> b(71,5);
  t=0;
  #pragma omp parallel for schedule(dynamic,3) reduction(+:t)
  for(auto&& x:b){x+=2;t+=x;}
  if(t!=497)return 2;
  std::array<Pair,5> p{};
  #pragma omp parallel for
  for(auto& [x,y]:p){x=1;y=2;}
  t=0;
  #pragma omp parallel for reduction(+:t)
  for(auto [x,y]:p)t+=x+y;
  if(t!=15)return 3;
  user::View v{a,a+7};
  t=0;
  #pragma omp parallel for collapse(2) schedule(guided) reduction(+:t)
  for(auto i:v) {
      for(const auto& j:b)t+=i*j;
  }
  if(t!=28*497)return 4;
  t=0;
  #pragma omp taskloop reduction(+:t)
  for(auto& x:a)t+=x;
  if(t!=5356)return 5;
  t=0;
  #pragma omp simd reduction(+:t)
  for(int i:a)t+=i;
  if(t!=5356)return 6;
  t=0;
  #pragma omp parallel for reduction(+:t)
  for(auto x:std::vector<int>(7,3))t+=x;
  if(t!=21)return 7;
  t=0;
  #pragma omp parallel for reduction(+:t)
  for(int x:{3,4,5})t+=x;
  if(t!=12)return 8;
  return 0;
}
EOF
cat >temps.cpp <<'EOF'
static int live;
struct Box {
 int a[4]={1,2,3,4};
 Box(){++live;}
 ~Box(){--live;}
 int *begin() { return a; }
 int *end() { return a+4; }
};
static Box &ref(Box&& x){return (Box&)x;}
int main(){
 int t=0;
 #pragma omp for
 for(int x:ref(Box())){ if(live==1)t+=x; }
 return live!=0||t!=10;
}
EOF
for src in ranges temps; do
  for opt in -O0 -O3; do
    "$c" -std=c++23 "$opt" -fopenmp "$src.cpp" -o run
    for t in 1 2 4; do OMP_NUM_THREADS=$t ./run; done
  done
  if test "${CHECK_RANGE_REFERENCE:-0}" = 1; then
    "${CXX:-g++}" -std=c++23 -O2 -fopenmp "$src.cpp" -o host
    OMP_NUM_THREADS=3 ./host
  fi
done
cat >bad.cpp <<'EOF'
void f(int *p){
  int a[4];
  #pragma omp for ordered(1)
  for(int& x:a)x=0;
}
EOF
if "$c" -std=c++23 -fopenmp -fsyntax-only bad.cpp >err 2>&1; then exit 1; fi
grep -q OpenMP err
