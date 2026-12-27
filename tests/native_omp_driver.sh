#!/bin/sh
# Exercise the public driver, real GNU runtime ABI and macro preprocessing.
set -eu
ulimit -c 0
c=$(realpath "$1")
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
cd "$d"
export OMP_NUM_THREADS=4 OMP_DYNAMIC=false OMP_WAIT_POLICY=passive FTLC_NOCACHE=1
cat >locks.cpp <<'EOF'
#include <omp.h>
#include <cstdio>
#include <omp.h>
#define OMP(x) _Pragma(#x)
#define N 4
int main() {
    static_assert(sizeof(omp_lock_t)==4 && alignof(omp_lock_t)==4);
    static_assert(sizeof(omp_nest_lock_t)==16 && alignof(omp_nest_lock_t)==8);
    omp_lock_t lock;
    omp_nest_lock_t nested;
    omp_init_lock(&lock);
    omp_init_nest_lock(&nested);
    if (!omp_test_lock(&lock)) return 1;
    omp_unset_lock(&lock);
    omp_set_nest_lock(&nested);
    if (omp_test_nest_lock(&nested)!=2) return 2;
    omp_unset_nest_lock(&nested);
    omp_unset_nest_lock(&nested);
    omp_set_schedule(omp_sched_dynamic,7);
    omp_sched_t schedule;
    int chunk;
    omp_get_schedule(&schedule,&chunk);
    if (schedule!=omp_sched_dynamic || chunk!=7) return 3;
    omp_set_dynamic(0);
    omp_set_num_threads(N);
    omp_set_max_active_levels(2);
    if (omp_get_dynamic() || omp_get_max_threads()!=N || omp_get_num_procs()<1 || omp_get_thread_limit()<N) return 4;
    if (omp_get_max_active_levels()!=2 || omp_get_level()!=0 || omp_in_parallel() || omp_get_active_level()) return 5;
    double before=omp_get_wtime();
    int count=0, mask=0, bad=0;
    OMP(omp parallel num_threads(N) reduction(|:mask,bad))
    {
        int tid=omp_get_thread_num();
        if (omp_get_team_size(1)!=N || omp_get_ancestor_thread_num(1)!=tid || omp_get_num_threads()!=N
            || !omp_in_parallel() || omp_get_active_level()!=1) bad=1;
        mask |= 1<<tid;
        for (int i=0; i<100; ++i) {
            omp_set_lock(&lock);
            ++count;
            omp_unset_lock(&lock);
        }
    }
    if (omp_get_wtime()<before || omp_get_wtick()<=0.) return 6;
    omp_destroy_lock(&lock);
    omp_destroy_nest_lock(&nested);
    std::printf("%d %d %d\n",mask,count,bad);
    return mask!=15 || count!=400 || bad;
}
EOF
for o in -O0 -O3; do
    "${CXX:-g++}" -fopenmp "$o" locks.cpp -o ref
    ./ref > expected
    "$c" "$o" locks.cpp -fopenmp -o test
    nm -Du test > symbols
    for sym in GOMP_parallel omp_get_wtime omp_get_wtick omp_set_lock omp_test_nest_lock omp_get_team_size; do
        grep -q " U $sym" symbols
    done
    ./test > actual
    cmp expected actual
done
"$c" -fopenmp -fsyntax-only locks.cpp
"$c" -fopenmp -MMD -MF app.d locks.cpp -o app
grep -q '^app:' app.d
if grep -q 'ftlc-link-' app.d; then exit 1; fi
./app >actual
cmp expected actual
"$c" -fopenmp --native-link -MD -MF locks.d -MT locks.o -c locks.cpp -o locks.o
grep -q 'omp.h' locks.d
"$c" -O3 -DNDEBUG -fopenmp locks.o -o split
./split >actual
cmp expected actual
"$c" -fopenmp --native-object -c locks.cpp -o locks.o
"${CXX:-g++}" -fopenmp locks.o -o hosted
./hosted >actual
cmp expected actual

cat >team.h <<'EOF'
namespace count { int mask(); }
EOF
cat >team.cpp <<'EOF'
#include "team.h"
#include <omp.h>
#define WORKERS 4
#define TEAM "omp parallel num_threads(WORKERS) reduction(|:bits)"
int count::mask() {
    int bits = 0;
    _Pragma(TEAM)
    { bits |= 1 << omp_get_thread_num(); }
    return bits;
}
EOF
cat >main.cpp <<'EOF'
#include "team.h"
int main() { return count::mask() != 15; }
EOF
"$c" -O3 -fopenmp main.cpp team.cpp -o multi
./multi
"$c" -fno-openmp -fopenmp -MMD -c main.cpp team.cpp
grep -q 'team.h' team.d
if grep -q 'omp.h' team.d; then exit 1; fi
"$c" -fopenmp -O3 -shared -Wl,-z,defs,-z,text team.o -o libteam.so
"${CXX:-g++}" main.cpp -L. -lteam '-Wl,-rpath,$ORIGIN' -o host
./host
"${CXX:-g++}" -fopenmp -c team.cpp -o gcc.o
"$c" -fopenmp main.o gcc.o -o reverse
./reverse
printf '%s\n' '-fopenmp -O3 -DNDEBUG main.o team.o -o response' > args
"$c" @args
./response
"$c" -fopenmp -x c++ - -x none team.o -o piped <main.cpp
./piped
if "$c" -fopenmp -c main.cpp team.cpp -o wrong.o 2>err; then exit 1; fi
grep -q 'single source' err
if "$c" -fopenmp -lgomp -l omp main.o team.o -o wrong 2>err; then exit 1; fi
grep -q 'mix OpenMP runtimes' err

cat >pre.cpp <<'EOF'
#define N 4
#define DO(x) _Pragma(#x)
#define REG "omp parallel num_threads(N)"
#pragma omp parallel num_threads(N)
DO(omp parallel num_threads(N))
_Pragma(REG)
#if 0
#pragma omp invalid
#endif
EOF
"$c" -E -P -fopenmp pre.cpp >pp
test "$(tr -d ' ' <pp | grep -c '^#pragmaompparallelnum_threads(4)$')" = 3
if grep -Eq 'invalid|GOMP|__ftl' pp; then exit 1; fi
cat >attributes.cpp <<'EOF'
#include <omp.h>
#if !__has_cpp_attribute(omp::directive) || !__has_cpp_attribute(omp::sequence)
#error missing OpenMP attributes
#endif
#define STR1(x) #x
#define STR(x) STR1(x)
#define REGION(x) _Pragma(STR(x))
#define TEAM 4
int main() {
    int bits=0, owners=0, sum=0, count=0;
    [[omp::directive(parallel num_threads(TEAM) reduction(|:bits))]]
    { bits |= 1 << omp_get_thread_num(); }
    [[omp::sequence(directive(parallel num_threads(TEAM) reduction(|:owners)),
                    omp::directive(for schedule(static,1)))]]
    for (int i=0; i<17; ++i) owners |= 1 << omp_get_thread_num();
    [[using omp: directive(parallel for num_threads(TEAM) reduction(+:sum))]]
    for (int i=0; i<17; ++i) sum += omp_get_num_threads();
    REGION(omp parallel num_threads(TEAM) reduction(+:count))
    { ++count; }
    return bits!=15 || owners!=15 || sum!=68 || count!=4;
}
EOF
for o in -O0 -O3; do
    "$c" -std=c++23 -fopenmp "$o" attributes.cpp -o attrs
    ./attrs
done
echo 'int main(){ [[omp::sequence(directive(parallel),bad())]] {} }' >bad.cpp
if "$c" -fopenmp bad.cpp -o bad 2>err; then exit 1; fi
grep -q 'OpenMP attribute' err
for flags in '-fopenmp' '-fno-openmp -fopenmp' '-fopenmp -fno-openmp-simd'; do
    "$c" $flags -dM -E -x c++ - </dev/null >macros
    grep -qx '#define _OPENMP 200203' macros
    grep -qx '#define __FTLC_OPENMP_SUBSET__ 1' macros
    grep -qx '#define _REENTRANT 1' macros
done
for flags in '-fno-openmp' '-fopenmp -fno-openmp' '-fopenmp-simd' '-fno-openmp-simd'; do
    "$c" $flags -dM -E -x c++ - </dev/null >macros
    if grep -Eq '^#define (_OPENMP|__FTLC_OPENMP_SUBSET__|_REENTRANT) ' macros; then exit 1; fi
done
"$c" -fopenmp-version=0 -fopenmp -dM -E -x c++ - </dev/null >macros
if grep -q '^#define _OPENMP ' macros; then exit 1; fi
grep -qx '#define __FTLC_OPENMP_SUBSET__ 1' macros
if "$c" -fopenmp -fopenmp-version=202111 -E pre.cpp >out 2>err; then exit 1; fi
grep -q 'compatibility value' err
cat >serial.cpp <<'EOF'
int main() {
    int n = 0;
    #pragma omp parallel num_threads(4) reduction(+:n)
    { ++n; }
    return n != 1;
}
EOF
for flags in '-fopenmp -fno-openmp' '--native-link -fno-openmp' '-fopenmp-simd'; do
    "$c" $flags serial.cpp -o serial
    ./serial
    if readelf -d serial | grep -q libgomp; then exit 1; fi
done
cat >simd.cpp <<'EOF'
#define WIDTH 4
#pragma omp parallel
#pragma omp parallel for simd num_threads(3) if(parallel: (1)) schedule(static,2) simdlen(WIDTH) reduction(+:n)
_Pragma("omp simd safelen(WIDTH)")
EOF
"$c" -E -P -fopenmp-simd simd.cpp >pp
test "$(grep -c '^#pragma omp simd' pp)" = 2
if grep -Eq 'parallel|schedule|num_threads|WIDTH' pp; then exit 1; fi
grep -q 'reduction' pp
grep -q 'safelen' pp

cat >runtime.c <<'EOF'
#include <omp.h>
int main(void) { omp_set_num_threads(3); return omp_get_max_threads() != 3; }
EOF
"$c" -fopenmp runtime.c -o runtime
./runtime

if command -v cmake >/dev/null && command -v ninja >/dev/null; then
    cat > CMakeLists.txt <<'EOF'
cmake_minimum_required(VERSION 3.16)
project(OpenMPDriver LANGUAGES CXX)
find_package(OpenMP REQUIRED COMPONENTS CXX)
add_executable(program team.cpp main.cpp)
target_link_libraries(program PRIVATE OpenMP::OpenMP_CXX)
EOF
    cmake -S . -B build -G Ninja -DCMAKE_CXX_COMPILER="$c" -DCMAKE_BUILD_TYPE=Release
    cmake --build build -j 1
    ./build/program
fi
echo 'native OpenMP driver tests passed'
