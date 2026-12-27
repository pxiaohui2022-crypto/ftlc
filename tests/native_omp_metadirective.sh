#!/bin/sh
set -eu
c=$(realpath "$1")
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
cd "$d"
export OMP_DYNAMIC=false OMP_NUM_THREADS=4 OMP_TARGET_OFFLOAD=DISABLED
cat >choice.cpp <<'EOF'
#include <omp.h>
int choose(int flag) {
  int sum=0, calls=0;
  #pragma omp metadirective when(device={kind(gpu)}: target teams distribute parallel for reduction(+:sum)) when(user={condition(score(8):++calls && flag)}: parallel for reduction(+:sum) num_threads(3)) otherwise(simd reduction(+:sum))
  for(int i=0;i<100;i++) sum+=i+omp_get_num_threads();
  if(calls!=1) return 1;
  return sum != 4950 + (flag ? 300 : 100);
}
int main() {
  if(choose(1)||choose(0)) return 1;
  int n=0;
  #pragma omp parallel num_threads(4) shared(n)
  {
    #pragma omp metadirective when(construct={parallel}: single) otherwise(nothing)
    {
      #pragma omp atomic update
      ++n;
    }
  }
  if(n!=1) return 2;
  int m=0;
  #pragma omp metadirective when(device={kind(cpu)}: parallel reduction(+:m) num_threads(2)) when(device={kind(cpu),arch(x86_64)}: parallel reduction(+:m) num_threads(3))
  { m++; }
  return m!=3?3:0;
}
EOF
cp choice.cpp choice.c
for opt in -O0 -O3; do
    for lang in c cpp; do
        "$c" -fopenmp "$opt" choice.$lang -o choice
        ./choice
    done
done
cat >features.c <<'EOF'
#pragma omp requires dynamic_allocators atomic_default_mem_order(acq_rel)
int main(void) {
    int n=0,k=0;
    #pragma omp metadirective when(device={isa("avx2")}: parallel num_threads(3) reduction(+:n)) default(nothing)
    { ++n; }
    #pragma omp metadirective when(implementation={requires(dynamic_allocators,atomic_default_mem_order(acq_rel))}: parallel num_threads(2) reduction(+:k))
    { ++k; }
    return n!=EXPECT || k!=2;
}
EOF
"$c" -fopenmp -march=x86-64 -DEXPECT=1 features.c -o features
./features
if grep -qw avx2 /proc/cpuinfo; then
    "$c" -fopenmp -march=x86-64-v3 -DEXPECT=3 features.c -o features
    ./features
fi
cat >exec.cpp <<'EOF'
int main(int argc,char** argv) {
    const char* text=argv[0];
    #pragma omp nothing
    #pragma omp error severity(warning) at(execution) message(text)
    if (argc>1) {
        #pragma omp error at(execution) message("execution rejected")
    }
    return 0;
}
EOF
"$c" -std=c++23 -fopenmp exec.cpp -o execute
./execute 2>err
grep -q './execute' err
if ./execute fail 2>err; then exit 1; fi
grep -q 'execution rejected' err
echo '#pragma omp error severity(warning) message("compile warning")
int main(){return 0;}' >warn.cpp
"$c" -fopenmp warn.cpp -o warn 2>err
grep -q 'compile warning' err
reject() {
    printf 'int main(){\n#pragma omp %s\n{}\nreturn 0;}\n' "$1" >bad.cpp
    rc=0
    "$c" -fopenmp -c bad.cpp -o bad.o >err 2>&1 || rc=$?
    test "$rc" = 1 && grep -q OpenMP err || { cat bad.cpp err; exit 1; }
}
reject 'metadirective when(device={kind(host),kind(cpu)}:parallel)'
reject 'metadirective otherwise() when(user={condition(1)}:parallel)'
reject 'metadirective when(user={condition()}:parallel)'
reject 'metadirective when(user={condition(score(-1):1)}:parallel)'
reject 'metadirective when(device={kind(score(1):host)}:parallel)'
reject 'metadirective when(device={kind(host)}: error message("host"))'
reject 'error at(execution) severity(warning) severity(fatal)'
echo 'native OpenMP metadirective and error tests passed'
