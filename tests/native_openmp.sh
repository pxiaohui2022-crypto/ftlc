#!/bin/sh
set -eu
c=$(realpath "$1")
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
cd "$d"
export OMP_NUM_THREADS=4 OMP_DYNAMIC=FALSE
cat > parallel.cpp <<'EOF'
#include <cstdio>
#include <cstddef>
#include <algorithm>
extern "C" int omp_get_num_threads();
extern "C" int omp_get_thread_num();
#define THREADS 4
int main() {
    int visits = 5;
    #pragma omp parallel num_threads(2) reduction(+:visits)
    { ++visits; }
    if (visits != 7) return 1;
    int nt = THREADS;
    for (int n=0; n<40; ++n) {
        int a[40] = {};
        double sum = 1.25;
        #pragma omp parallel for schedule(static) num_threads(nt) if(n>=5) reduction(+:sum)
        for (int i=0; i<n; i++) {
            a[i] = omp_get_num_threads()*10 + omp_get_thread_num();
            if (i%3 == 0) continue;
            sum += i;
        }
        for (int i=0; i<n; ++i) std::printf("%d,", a[i]);
        std::size_t z = n;
        int s = 0;
        #pragma omp parallel for schedule(static,1) num_threads(THREADS) reduction(+:s)
        for (std::size_t i=1; i<=z; ++i) { s += (int)i*(1+omp_get_thread_num()); }
        std::printf("%d %g %d\n", n, sum, s);
    }
    double mx=-100, mn=100;
    #pragma omp parallel for reduction(max:mx)
    for (int i=0; i<37; ++i) { mx=std::max(mx, -40.+i); }
    #pragma omp parallel for reduction(min:mn)
    for (int i=0; i<37; ++i) { mn=std::min(mn, 40.-i); }
    if (mx != -4 || mn != 4) return 2;
    struct Range { std::size_t rows; } r{1031};
    int hits[1031];
    #pragma omp parallel for schedule(static) if(r.rows > 32)
    for (std::size_t i=0; i<r.rows; ++i) hits[i] = 0;
    double a=1, b=3;
    int mask=0;
    #pragma omp parallel for schedule(dynamic, 256) reduction(+:a,b) reduction(|:mask)
    for (std::size_t i=0; i<r.rows; ++i) {
        ++hits[i];
        a += i;
        b += 2*i;
        mask |= 1 << (i%8);
    }
    for (int x : hits) if (x != 1) return 3;
    return a != 530966 || b != 1061933 || mask != 255;
}
EOF
g++ -fopenmp -O3 parallel.cpp -o ref
./ref >expected
for o in -O0 -O3; do
    "$c" --native-link -fopenmp "$o" parallel.cpp -o run
    nm -D run | grep -q GOMP_parallel
    ./run >actual
    cmp expected actual
done
for bad in 'parallel for schedule(guided)' 'parallel num_threads(0)' 'parallel private(x)' \
           'parallel reduction(*:x)' 'barrier' 'parallel for schedule(static,2)'; do
    printf 'int main(){int x=0;\n#pragma omp %s\nfor(int i=0;i<2;++i){++x;} return x;}\n' "$bad" >bad.cpp
    if "$c" --native-link -fopenmp bad.cpp -o bad 2>err; then exit 1; fi
    grep -q OpenMP err
done
echo 'native OpenMP tests passed'
