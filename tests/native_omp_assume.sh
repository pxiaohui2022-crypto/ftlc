#!/bin/sh
set -eu
ulimit -c 0
c=$(realpath "$1")
cc=${CC:-gcc}
cxx=${CXX:-g++}
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
cd "$d"
export OMP_TARGET_OFFLOAD=DISABLED OMP_NUM_THREADS=3 OMP_DYNAMIC=false OMP_WAIT_POLICY=passive

cat >holds.c <<'EOF'
#pragma omp assumes absent(target, teams)
static int counter;
static int probe(void) { return ++counter; }
#pragma omp begin assumes no_parallelism
int calc(int n) {
    int t=0;
    #pragma omp assume holds(n>0) holds(probe()) no_openmp_routines
    { t=n+1; }
    return t;
}
#pragma omp end assumes
int main(void) {
    int sum=0;
    #pragma omp assume contains(parallel,for) absent(target)
    {
        #pragma omp parallel for reduction(+:sum)
        for(int i=0;i<10;++i) sum+=calc(i+1);
    }
    return sum!=65 || counter!=0;
}
EOF
cp holds.c holds.cpp
for opt in -O0 -O3; do
    for f in holds.c holds.cpp; do
        "$c" -fopenmp "$opt" "$f" -o run
        ./run
    done
done
bad() {
    printf '%b\n' "$1" >bad.cpp
    rc=0
    "$c" -std=c++23 -fopenmp -c bad.cpp -o bad.o >err 2>&1 || rc=$?
    test "$rc" = 1 && grep -Eq "$2" err || { cat bad.cpp err; exit 1; }
}
bad 'void f(){\n#pragma omp assume holds(unknown>0)\n{}}' 'undeclared'
bad '#pragma omp assumes no_parallelism no_parallelism\nint f();' 'repeated OpenMP'
bad '#pragma omp assumes contains(nonsense)\nint f();' 'invalid directive'
bad '#pragma omp begin assumes absent(parallel)\nint f();' 'missing OpenMP'
bad '#pragma omp begin assumes no_parallelism\nnamespace Q {\n#pragma omp end assumes\n}' 'different scope'
bad '#pragma omp end assumes' 'unmatched OpenMP'
bad '#pragma omp assume holds(1)\n{}' 'invalid scope'
