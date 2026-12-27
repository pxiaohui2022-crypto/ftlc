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
namespace sample { using Index = std::size_t; }
int main() {
    int visits = 5;
    #pragma omp parallel num_threads(2) reduction(+:visits)
    { ++visits; }
    if (visits != 7) return 1;
    int steps = 0;
    #pragma omp parallel for schedule(static) reduction(+:steps)
    for (int i=0; i<37; ++i) {
        for (int j=0; j<37; ++j) {
            if (j == i) { break; }
            ++steps;
        }
    }
    if (steps != 666) return 5;
    int data[1031], check[1031], count = 0;
    std::fill_n(data, 1031, -999);
    std::fill_n(check, 1031, -999);
    #pragma omp parallel num_threads(THREADS)
    {
        int tid = omp_get_thread_num();
        #pragma omp for schedule(static)
        for (sample::Index i=0; i<1031; ++i) { data[i] = 2*i + tid; }
        #pragma omp for schedule(static,1)
        for (int i=0; i<1031; ++i) { check[i] = data[1030-i] - 2*(1030-i); }
        #pragma omp single
        { ++count; }
        #pragma omp barrier
        if (count != 1) check[tid] = -1;
    }
    for (int x : check) std::printf("%d", x);
    if (count != 1) return 4;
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
    struct Range { std::size_t rows; std::size_t size() const { return rows; } } r{1031};
    int hits[1031];
    #pragma omp parallel for schedule(static) if(r.rows > 32)
    for (std::size_t i=0; i<r.size(); ++i) hits[i] = 0;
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
for bad in 'parallel for schedule(guided,0)' 'parallel num_threads(0)' 'parallel private(x) shared(x)' \
           'parallel reduction(*:x) reduction(+:x)' 'barrier nowait' 'parallel for schedule(static,-2)'; do
    printf 'int main(){int x=0;\n#pragma omp %s\nfor(int i=0;i<2;++i){++x;} return x;}\n' "$bad" >bad.cpp
    if "$c" --native-link -fopenmp bad.cpp -o bad 2>err; then exit 1; fi
    grep -q OpenMP err
done
for bad in 'for schedule(dynamic,0)' 'for nowait nowait' 'parallel nowait' 'single nowait copyprivate(x)' 'barrier nowait'; do
    printf 'int main(){\n#pragma omp parallel\n{\n#pragma omp %s\nfor(int i=0;i<2;++i){}\n}}\n' "$bad" >bad.cpp
    if "$c" --native-link -fopenmp bad.cpp -o bad 2>err; then exit 1; fi
    grep -q OpenMP err
done
cat > bad.cpp <<'EOF'
int main() {
    #pragma omp parallel for
    for (int i=0; i<10; ++i) {
        for (int j=0; j<5; ++j) { if (j == i) break; }
        if (i == 3) { break; }
    }
}
EOF
if "$c" --native-link -fopenmp bad.cpp -o bad 2>err; then exit 1; fi
grep -q 'control flow' err
cat > chunks.cpp <<'EOF'
extern "C" void fill(int lo, int hi, int *a) {
    #pragma omp parallel for schedule(dynamic)
    for (int i=lo; i<hi; ++i) {
        if (i%5==0) continue;
        ++a[i-lo];
    }
    #pragma omp parallel for schedule(dynamic,7)
    for (int i=lo; i<hi; ++i) { a[i-lo]+=2; }
    #pragma omp parallel for schedule(static)
    for (int i=lo; i<hi; ++i) { a[i-lo]+=4; }
}
EOF
cat > check.cpp <<'EOF'
#include <initializer_list>
extern "C" void fill(int, int, int*);
int main() {
    for (int start : {-2147483647, -121, 0, 2147483000}) {
        for (int n : {0,1,6,7,8,127,508}) {
            int a[509]={};
            fill(start,start+n,a);
            if (a[n]!=0) return 1;
            for (int j=0; j<n; ++j)
                if (a[j]!=6+((start+j)%5!=0)) return 2;
        }
    }
}
EOF
for o in -O0 -O3; do
    "$c" --native-link -fopenmp "$o" -c chunks.cpp -o chunks.o
    g++ -fopenmp chunks.o check.cpp -o chunks
    if nm -D chunks | grep -q GOMP_atomic_start; then exit 1; fi
    for t in 1 2 4; do OMP_NUM_THREADS=$t ./chunks; done
done
echo 'native OpenMP tests passed'
