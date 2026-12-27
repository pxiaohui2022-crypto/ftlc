#!/bin/sh
set -eu
ulimit -c 0
c=$(realpath "$1")
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
cd "$d"
export OMP_DYNAMIC=false OMP_WAIT_POLICY=passive

cat > good.cpp <<'EOF'
#include <algorithm>
#include <cmath>
struct Base { virtual int size() const = 0; };
struct Range final : Base {
    int size() const override { return 2; }
    bool includes(int n) const {
        return std::hypot(std::max(double(n), 0.), 0.) <= size();
    }
};
static bool check(int n) { Range range; return range.includes(n); }
static int add(int n) { return n+1; }
int main(int argc, char**) {
    contract_assert(check(argc));
    int sum=0;
    #pragma omp parallel for num_threads(3) reduction(+:sum)
    for (int i=0; i<20; ++i) sum += add(i);
    return sum != 210;
}
EOF
for opt in -O0 -O3; do
    "$c" --native-link -std=c++26 -fcontracts -fopenmp "$opt" good.cpp -lm -o run
    ./run
    ./run a
    rc=0
    ./run a b 2>err || rc=$?
    test "$rc" = 134
    grep -q 'assertion_kind: assert, semantic: enforce' err
done

cat > vector.cpp <<'EOF'
#include <immintrin.h>
int main(){
    double a[256];
    for(int i=0;i<256;i++)a[i]=i;
    #pragma omp parallel for
    for(int i=0;i<128;i++) {
        __m128d v = _mm_loadu_pd(a+2*i);
        _mm_storeu_pd(a+2*i,_mm_add_pd(v,v));
    }
    for(int j=0;j<256;j++) if(a[j]!=2*j)return 1;
}
EOF
for opt in -O0 -O3; do
    "$c" --native-link -std=c++23 -fnative-cxx -fopenmp "$opt" vector.cpp -o vector
    OMP_NUM_THREADS=3 ./vector
done

reject() {
    if "$c" --native-link -fnative-cxx -std=c++26 -fcontracts -fopenmp -O3 -c bad.cpp -o bad.o 2>err; then
        cat bad.cpp >&2
        exit 1
    fi
    grep -q "error: .*$1" err || { cat err >&2; exit 1; }
}
for predicate in \
    'int external(int); int callee(int i){return external(i);}' \
    'extern "C" int callee(int);' \
    'int callee(int i) noexcept(false){return i;}' \
    'int callee(int i){if(i<0) throw i;return i;}' ; do
    cat >bad.cpp <<EOF
$predicate
static int relay(int i){return callee(i);}
int main(int n,char**) {contract_assert(relay(n)>0);}
EOF
    reject 'potentially throwing contract predicates'
    cat >bad.cpp <<EOF
$predicate
static int relay(int i){return callee(i);}
int main(int n,char**) {
    int sum=0;
    #pragma omp parallel for reduction(+:sum)
    for(int i=0;i<8;++i) sum+=relay(i-n);
    return sum;
}
EOF
    case "$predicate" in
        *external*|'extern "C" '*)
            "$c" -std=c++26 -fnative-cxx -fopenmp -O3 -c bad.cpp -o worker.o
            nm -u worker.o | grep -q '__gxx_personality_v0'
            cat >callee.cpp <<'EOF'
#include <cstdlib>
#include <exception>
struct Guard {
    Guard(){std::set_terminate([]{std::_Exit(86);});}
} guard;
int external(int){throw 42;}
extern "C" int callee(int){throw 42;}
extern "C" void GOMP_parallel(void (*fn)(void*),void* data,unsigned,unsigned){
    try {fn(data);} catch (...) {std::_Exit(85);}
    std::_Exit(84);
}
EOF
            "${CXX:-g++}" -fopenmp callee.cpp worker.o -o edge
            rc=0
            ./edge || rc=$?
            test "$rc" = 86
            ;;
        *) reject 'may escape OpenMP worker' ;;
    esac
done
cat >bad.cpp <<'EOF'
struct Base { virtual int size() const { return 3; } };
void check(const Base& x) { contract_assert(x.size()>0); }
EOF
reject 'potentially throwing contract predicates'
cat >bad.cpp <<'EOF'
extern "C" void check(int (*f)(int), int n) { contract_assert(f(n)>0); }
EOF
reject 'potentially throwing contract predicates'
echo 'native non-throwing call graph tests passed'
