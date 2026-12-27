#!/bin/sh
set -eu
cc=$(realpath "$1")
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
cd "$tmp"
export OMP_DYNAMIC=false
cat > grid.cpp <<'EOF'
#include <cstdint>
extern "C" int omp_get_thread_num();
extern "C" int omp_get_num_threads();
int grid(int lo, int hi, int first, int last) {
    int a[256]{}, owners[256]{};
    int cols = last - first + 1;
    int total = 0;
    using Index = std::int64_t;
    #pragma omp parallel for collapse(2) schedule(static) reduction(+:total)
    for (Index r=lo; r<hi; ++r)
        for (int c=first; c<=last; c++) {
            if (r == c) continue;
            ++a[(r-lo)*cols+c-first];
            total += 2*r+c;
        }
    #pragma omp parallel for schedule(dynamic,3) collapse(2)
    for (int r=lo; r<hi; r++)
        for (int c=first; c<=last; ++c)
            for (int k=0; k<2; ++k) a[(r-lo)*cols+c-first]+=2;
    #pragma omp parallel for collapse(2) schedule(dynamic)
    for (int r=lo; r<hi; ++r)
        for (int c=first; c<=last; ++c) a[(r-lo)*cols+c-first]+=8;
    #pragma omp parallel
    {
        #pragma omp for collapse(2) schedule(static,1)
        for (int r=lo; r<hi; ++r)
            for (int c=first; c<=last; ++c) {
                int i=(r-lo)*cols+c-first;
                owners[i] = 1 + omp_get_thread_num() - i%omp_get_num_threads();
            }
    }
    int n=0;
    for (int r=lo; r<hi; ++r)
        for (int c=first; c<=last; ++c) {
            if (owners[n]!=1 || a[n]!=12+(r!=c)) return 1;
            if (r!=c) total -= 2*r+c;
            ++n;
        }
    return total!=0 || a[n]!=0 || owners[n]!=0;
}
int main() {
    return grid(-8,9,-4,8) || grid(-1,0,0,0) || grid(1,1,1,4)
        || grid(0,2,2,1) || grid(8,3,6,1);
}
EOF
for c in gcc ft0 ft3; do
    case $c in
        gcc) set -- g++ -O3 ;;
        ft0) set -- "$cc" --native-link -O0 ;;
        ft3) set -- "$cc" --native-link -O3 ;;
    esac
    "$@" -fopenmp -std=c++23 grid.cpp -o grid
    for t in 1 2 4; do OMP_NUM_THREADS=$t ./grid; done
done
for inner in 'for(int j=i;j<3;j++){}' 'for(int j=0;j<i;j++){}' \
             'for(int j=0;j<3;j++){break;}' '++x;'; do
    printf 'int main(){int x=0;\n#pragma omp parallel for collapse(2)\nfor(int i=0;i<3;i++) %s\n}\n' "$inner" > bad.cpp
    if "$cc" --native-link -fopenmp -c bad.cpp -o bad.o 2>err; then exit 1; fi
    grep -q OpenMP err
done
echo 'native OpenMP collapse tests passed'
