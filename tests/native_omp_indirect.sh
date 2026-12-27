#!/bin/sh
set -eu
ulimit -c 0
c=$(realpath "$1")
cc=${CC:-gcc}
cxx=${CXX:-g++}
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
cd "$d"
export OMP_TARGET_OFFLOAD=DISABLED OMP_NUM_THREADS=3 OMP_DYNAMIC=false

cat >calls.c <<'EOF'
typedef int (*old)();
static int plus(void) { return 11; }
static int minus(void) { return -4; }
static int mix(int n, double y) { return n + (int)(4*y); }
#pragma omp declare target enter(plus, minus, mix) indirect
int run(int m) {
    old fp = m ? plus : minus;
    old transform = mix;
    int answer = 0;
    #pragma omp target map(from:answer)
    answer = fp() + transform((unsigned char)8, 2.25f);
    return answer;
}
int each(int (*callback)(int)) {
    int sum = 0;
    #pragma omp parallel for reduction(+:sum)
    for (int i=0;i<17;++i) sum += callback(i);
    return sum;
}
EOF
cat >host.c <<'EOF'
int run(int), each(int (*)(int));
static int twice(int x) {return x + x;}
int main(void) { return run(1)!=28 || run(0)!=13 || each(twice)!=272; }
EOF
cat >edge.cpp <<'EOF'
#include <exception>
#include <cstdlib>
extern "C" int each(int (*)(int));
extern "C" int foreign(int) { throw 42; }
int main() {
    std::set_terminate([]{std::_Exit(77);});
    try { each(foreign); } catch (...) { return 1; }
    return 2;
}
EOF
for opt in -O0 -O3; do
    "$cc" -std=c17 -fopenmp "$opt" calls.c host.c -o reference
    ./reference
    "$c" -std=c17 -fopenmp "$opt" -c calls.c -o calls.o
    "$c" -std=c17 -fopenmp "$opt" host.c calls.o -o calls
    ./calls
    "$cxx" -fopenmp "$opt" edge.cpp calls.o -o edge
    rc=0
    OMP_NUM_THREADS=1 ./edge || rc=$?
    test "$rc" = 77
done
# In C23 () is a prototype with zero parameters.
cat >bad.c <<'EOF'
int call(int (*p)()) { return p(3); }
EOF
if "$c" -std=c23 -fopenmp -c bad.c -o bad.o 2>err; then exit 1; fi
grep -q 'too many arguments' err
