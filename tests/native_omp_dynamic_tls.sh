#!/bin/sh
# Outlining must keep the enclosing function's TLS name and discriminator.
set -eu
c=$(realpath "$1")
host=${CXX:-g++}
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
cd "$d"
export LC_ALL=C OMP_NUM_THREADS=4 OMP_DYNAMIC=false OMP_PROC_BIND=false
cat >owner.cpp <<'EOF'
#include <omp.h>
extern "C" int seed() noexcept { return 100+omp_get_thread_num(); }
namespace state { thread_local int value=seed(); }
extern "C" int left(int), right(int);
int main() { return left(0) || right(1) || state::value!=104; }
EOF
cat >step.cpp <<'EOF'
#include <omp.h>
extern "C" int seed() noexcept;
namespace state { extern thread_local int value; }
inline int step(int round) {
    int errors=0;
    thread_local int local=70;
    if (local++!=70+round) ++errors;
    #pragma omp parallel num_threads(4) reduction(+:errors)
    {
        int t=omp_get_thread_num();
        thread_local int local=seed();
        if (local++!=100+t+round || state::value!=100+t+2*round) ++errors;
        state::value+=2;
    }
    #pragma omp parallel num_threads(4) reduction(+:errors)
    {
        int t=omp_get_thread_num();
        thread_local int local=seed()+10;
        if (local++!=110+t+round || state::value!=102+t+2*round) ++errors;
    }
    return errors;
}
extern "C" int NAME(int round) { return step(round); }
EOF
for opt in -O0 -O3; do
    "$host" "$opt" -fopenmp -c owner.cpp -o owner.g.o
    "$c" --native-link "$opt" -fopenmp -c owner.cpp -o owner.f.o
    for side in left right; do
        "$host" "$opt" -fopenmp -DNAME="$side" -c step.cpp -o "$side.g.o"
        "$c" --native-link "$opt" -fopenmp -DNAME="$side" -c step.cpp -o "$side.f.o"
    done
    for abi in g f; do
        readelf -sW "left.$abi.o" | awk '$4=="TLS" && $5=="UNIQUE" {print $8}' | sort >"$abi.names"
    done
    test "$(wc -l < f.names)" -eq 5
    cmp g.names f.names
    for owner in g f; do
        for sides in 'left.f.o right.g.o' 'left.g.o right.f.o' 'left.f.o right.f.o' 'left.g.o right.g.o'; do
            "$host" -fopenmp "owner.$owner.o" $sides -o run
            ./run
        done
    done
done
echo 'native OpenMP dynamic TLS tests passed'
