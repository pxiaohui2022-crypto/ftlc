#!/bin/sh
set -eu
export LC_ALL=C
c=$(realpath "$(command -v "$1")")
toolchain=$(realpath "$(dirname "$0")/../docs/cmake/ftlc.cmake")
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
cd "$d"
cat >CMakeLists.txt <<'EOF'
cmake_minimum_required(VERSION 3.28)
project(unit_graph LANGUAGES CXX)
if(NOT CMAKE_CXX_COMPILER_ID STREQUAL "FTLC")
  message(FATAL_ERROR "unexpected compiler")
endif()
set(CMAKE_CXX_STANDARD 26)
set(CMAKE_CXX_STANDARD_REQUIRED ON)
set(CMAKE_CXX_EXTENSIONS OFF)
add_library(math STATIC)
target_include_directories(math PRIVATE "include dir")
target_compile_definitions(math PRIVATE SCALE=5)
target_sources(math PUBLIC FILE_SET CXX_MODULES FILES math.cppm part.cppm)
target_sources(math PRIVATE impl.cpp)
add_executable(app main.cpp)
target_compile_definitions(app PRIVATE SCALE=9)
target_link_libraries(app PRIVATE math)
EOF
mkdir 'include dir'
echo '#define SEED 36' >'include dir/defaults.hpp'
echo '#include "defaults.hpp"
#define VALUE (SEED + SCALE)' >'include dir/settings.hpp'
echo 'module;
#include "settings.hpp"
export module math:part;
export inline constexpr int value = VALUE;' >part.cppm
echo 'export module math;
export import :part;
export int call();' >math.cppm
echo 'module math;
int call(){ return value+1; }' >impl.cpp
echo 'import math;
#if SCALE!=9 || defined(SEED) || defined(VALUE)
#error leaked module configuration
#endif
int main(){return call()!=42 || value!=41;}' >main.cpp
cmake -G Ninja -S . -B build -DCMAKE_BUILD_TYPE=Release "-DCMAKE_TOOLCHAIN_FILE=$toolchain" "-DCMAKE_CXX_COMPILER=$c"
cmake --build build --parallel 2 --verbose
./build/app
test -s build/libmath.a
test -s build/CMakeFiles/math.dir/math-part.gcm
test -s build/CMakeFiles/math.dir/math.gcm
test ! -d build/.ftlc-modules
cmake --build build >noop.log
grep -q 'no work to do' noop.log || { cat noop.log; exit 1; }
# A semantic change to a transitive interface must cause a rebuild. The
# direct consumer sees both a new constant and a new out-of-line result.
echo '#define SEED 37' >'include dir/defaults.hpp'
cmake --build build --parallel 2 --verbose
rc=0
./build/app || rc=$?
test "$rc" = 1
echo 'import math;
int main(){return call()!=43 || value!=42;}' >main.cpp
cmake --build build --parallel 2 --verbose
./build/app
echo 'native CMake module build tests passed'
