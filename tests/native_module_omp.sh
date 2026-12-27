#!/bin/sh
# OpenMP runtime support is a property of each compiled unit. A consuming
# translation unit need not enable pragma lowering to instantiate its imports.
set -eu
export LC_ALL=C OMP_NUM_THREADS=4 OMP_DYNAMIC=false OMP_WAIT_POLICY=passive
c=$(realpath "$1")
toolchain=$(realpath "$(dirname "$0")/../docs/cmake/ftlc.cmake")
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
cd "$d"
build() { "$c" -std=c++26 -fmodules "$@"; }
cat >worker.cppm <<'EOF'
module;
#include <omp.h>
export module worker;
export int team_sum() {
    int n=0;
    #pragma omp parallel for reduction(+:n)
    for (int i=0;i<42;i++) n+=omp_get_num_threads();
    return n;
}
EOF
cat >inline.cppm <<'EOF'
export module helpers;
export inline int count() {
    int n=0;
    #pragma omp parallel
    {
        #pragma omp critical(sum_lock)
        ++n;
    }
    return n;
}
EOF
cat >sum.hpp <<'EOF'
inline int twice() {
    int total=0;
    #pragma omp parallel reduction(+:total)
    { total+=2; }
    return total;
}
EOF
cat >main.cpp <<'EOF'
import worker;
import helpers;
import "sum.hpp";
int main() {
    if(team_sum()!=168 || count()!=4 || twice()!=8) return 1;
#ifdef _OPENMP
    int n=0;
    #pragma omp parallel
    {
        #pragma omp critical(sum_lock)
        ++n;
    }
    if(n!=4) return 2;
#endif
    return 0;
}
EOF
build -fopenmp -c worker.cppm -o worker.o
build -fopenmp -c inline.cppm -o inline.o
build -fopenmp -fmodule-header=user sum.hpp
for mode in none -fopenmp; do
    if [ "$mode" = none ]; then build -c main.cpp -o main.o
    else build -fopenmp -c main.cpp -o main.o
    fi
    build -fopenmp main.o worker.o inline.o -o run
    ./run
done
build --precompile -fopenmp worker.cppm -o worker.pcm
build -c worker.pcm -o pcm.o
build -fopenmp main.o pcm.o inline.o -o rebuilt
./rebuilt
# <omp.h> declarations also apply when the consumer has no active pragmas.
echo '#include <omp.h>
int main(){return omp_get_max_threads()!=4;}' >api.cpp
build -c api.cpp -o api.o
build -fopenmp api.o -o api
./api
# A generated prelude is distinct from user declarations before module;.
echo 'int first;
module;
export module bad;
export void f(){
    #pragma omp parallel
    {}
}' >bad.cppm
rc=0
build -fopenmp -c bad.cppm -o bad.o >err 2>&1 || rc=$?
test "$rc" -gt 0 && test "$rc" -lt 128 && grep -q 'misplaced global module fragment' err || { cat err; exit 1; }
if command -v cmake >/dev/null && command -v ninja >/dev/null; then
    cat >CMakeLists.txt <<'EOF'
cmake_minimum_required(VERSION 3.28)
project(modules_omp LANGUAGES CXX)
set(CMAKE_CXX_STANDARD 26)
set(CMAKE_CXX_STANDARD_REQUIRED ON)
set(CMAKE_CXX_EXTENSIONS OFF)
find_package(OpenMP REQUIRED COMPONENTS CXX)
add_library(work STATIC)
target_sources(work PUBLIC FILE_SET CXX_MODULES FILES worker.cppm)
target_link_libraries(work PUBLIC OpenMP::OpenMP_CXX)
add_executable(app check.cpp)
target_link_libraries(app PRIVATE work)
EOF
    echo 'import worker;
int main(){return team_sum()!=168;}' >check.cpp
    cmake -G Ninja -S . -B build "-DCMAKE_TOOLCHAIN_FILE=$toolchain" "-DCMAKE_CXX_COMPILER=$c"
    cmake --build build --parallel 2
    ./build/app
    cmake --build build >noop.log
    grep -q 'no work to do' noop.log || { cat noop.log; exit 1; }
fi
echo 'native module OpenMP tests passed'
