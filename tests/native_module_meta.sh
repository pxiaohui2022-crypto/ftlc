#!/bin/sh
# A provider's global module fragment must be usable by its inline definitions
# when replayed, without leaking private headers into another translation unit.
set -eu
export LC_ALL=C
c=$(realpath "$1")
toolchain=$(realpath "$(dirname "$0")/../docs/cmake/ftlc.cmake")
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
cd "$d"
build() { "$c" -std=c++26 -fmodules -freflection "$@"; }
reject() {
    echo "$1" >reject.cpp
    rc=0
    build -c reject.cpp -o bad.o >err 2>&1 || rc=$?
    test "$rc" -gt 0 && test "$rc" -lt 128 && grep -q 'require.*<meta>' err || { cat err; exit 1; }
}
cat >provider.cppm <<'EOF'
module;
#include <meta>
export module model;
export struct Row { int x,y,z; };
export inline int score() {
    using std::meta::size_of;
    static_assert(size_of(^^Row)==3*sizeof(int));
    return 42;
}
export inline int field_sum(const Row& item) {
    int total=0;
    template for (constexpr auto m : std::define_static_array(
        std::meta::nonstatic_data_members_of(^^Row, std::meta::access_context::unchecked()))) {
        total += item.[:m:];
    }
    return total;
}
EOF
cat >consumer.cpp <<'EOF'
import model;
int main(){return score()!=42 || field_sum(Row{7,12,23})!=42;}
EOF
build --precompile provider.cppm -o model.pcm
build -c model.pcm -o model.o
build -fmodule-file=model=model.pcm consumer.cpp model.o -o consumer
./consumer
build -c provider.cppm -o model.o
reject 'import model;
static_assert(std::meta::size_of(^^Row)==3*sizeof(int));'
reject 'import model;
constexpr std::meta::info type=^^Row;'
reject 'import model;
static_assert(std::is_string_literal("x"));'
reject 'import model;
using std::meta::info;'
reject 'import model;
namespace m=std::meta;
using m::size_of;'
echo 'import model;
namespace m=std::meta;
using namespace m;
int main(){return score()!=42;}' >alias.cpp
build alias.cpp model.o -o alias
./alias
echo '#include <meta>
import model;
namespace m=std::meta;
static_assert(m::size_of(^^Row)==3*sizeof(int));
int main(){return score()!=42;}' >explicit.cpp
build explicit.cpp model.o -o explicit
./explicit
build -x c++-system-header meta
for through in '<meta>' std std.compat; do
    echo "export module facade;
export import model;
export import $through;" >facade.cppm
    build -c facade.cppm -o facade.o
    echo 'import facade;
using std::meta::info;
constexpr info t=^^Row;
static_assert(std::meta::size_of(t)==3*sizeof(int));
int main(){return score()!=42;}' >run.cpp
    build run.cpp model.o facade.o -o run
    ./run
done
if command -v cmake >/dev/null && command -v ninja >/dev/null; then
    # Expanding the constexpr range must not create a runtime reflection
    # container or leave its destructor in the outlined worker.
    cat >calc.cppm <<'EOF'
module;
#include <omp.h>
export module calc;
export import model;
export int aggregate(int n) {
    int sum=0;
    #pragma omp parallel for reduction(+:sum)
    for (int i=0;i<n;++i) {
        Row item{i,2,3};
        sum+=field_sum(item)+omp_get_num_threads();
    }
    return sum;
}
EOF
    cat >client.cpp <<'EOF'
#include <meta>
import calc;
static_assert(std::meta::nonstatic_data_members_of(^^Row, std::meta::access_context::unchecked()).size()==3);
int main() {
    Row item{7,12,23};
    return field_sum(item)!=42 || aggregate(64)!=64*(2+3+4)+63*64/2;
}
EOF
    cat >CMakeLists.txt <<'EOF'
cmake_minimum_required(VERSION 3.28)
project(triple LANGUAGES CXX)
set(CMAKE_CXX_STANDARD 26)
set(CMAKE_CXX_STANDARD_REQUIRED ON)
set(CMAKE_CXX_EXTENSIONS OFF)
find_package(OpenMP REQUIRED COMPONENTS CXX)
add_library(calc STATIC)
target_compile_options(calc PUBLIC -freflection)
target_sources(calc PUBLIC FILE_SET CXX_MODULES FILES provider.cppm calc.cppm)
target_link_libraries(calc PUBLIC OpenMP::OpenMP_CXX)
add_executable(client client.cpp)
target_link_libraries(client PRIVATE calc)
EOF
    cmake -G Ninja -S . -B graph "-DCMAKE_TOOLCHAIN_FILE=$toolchain" "-DCMAKE_CXX_COMPILER=$c" -DCMAKE_BUILD_TYPE=Release
    cmake --build graph --parallel 2
    OMP_NUM_THREADS=4 OMP_DYNAMIC=false ./graph/client
fi
echo 'native reflection module header tests passed'
