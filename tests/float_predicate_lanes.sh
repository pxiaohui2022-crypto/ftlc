#!/bin/sh
set -eu
c=$(realpath "$1")
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
cd "$d"
cat > predicates.h <<'EOF'
#define PREDICATES(X) \
    X(f_eq, float, int, ==) X(f_ne, float, float, !=) \
    X(f_lt, float, int, <)  X(f_le, float, float, <=) \
    X(f_gt, float, int, >)  X(f_ge, float, float, >=) \
    X(d_eq, double, double, ==) X(d_ne, double, int, !=) \
    X(d_lt, double, double, <)  X(d_le, double, int, <=) \
    X(d_gt, double, double, >)  X(d_ge, double, int, >=)
EOF
cat > loops.cpp <<'EOF'
#include "predicates.h"
#define LOOP(name, T, U, op) \
    extern "C" void name(int n, const T* a, const T* b, U* out) { \
        for (int i = 0; i < n; ++i) out[i] = a[i] op b[i]; \
    }
PREDICATES(LOOP)
extern "C" void threshold(int n, const float* x, int* out) {
    for (int i = 0; i < n; ++i) out[i] = x[i] < 1. + 0x1p-30;
}
extern "C" void shared(int n, const double* x, int* flags, double* weights) {
    for (int i = 0; i < n; ++i) {
        bool positive = x[i] > 0;
        flags[i] = positive;
        weights[i] = positive;
    }
}
EOF
cat > check.cpp <<'EOF'
#include <cfenv>
#include <cmath>
#include <cstring>
#include <type_traits>
#include "predicates.h"
#define DECLARE(name, T, U, op) extern "C" void name(int, const T*, const T*, U*);
PREDICATES(DECLARE)
extern "C" void threshold(int, const float*, int*);
extern "C" void shared(int, const double*, int*, double*);

template<class T, class U, class Compare>
bool check(void (*loop)(int, const T*, const T*, U*), Compare compare) {
    constexpr int size = 160;
    T a[size], b[size];
    U result[size], reference[size];
    T values[] = {T(0), T(-0.), T(1), T(-1), T(0x1p-149), T(-0x1p-149),
                  T(INFINITY), T(-INFINITY), T(NAN), T(0.5), T(-0.25)};
    for (int j = 0; j < size; ++j) {
        a[j] = values[j % 11];
        b[j] = values[(j / 11) % 11];
    }
    for (int n = -1; n <= 137; ++n) {
        for (int j = 0; j < size; ++j) result[j] = reference[j] = 7;
        std::feclearexcept(FE_ALL_EXCEPT);
        for (int i = 0; i < n; ++i) reference[i+3] = compare(a[i+1], b[i+2]);
        int flags = std::fetestexcept(FE_ALL_EXCEPT);
        std::feclearexcept(FE_ALL_EXCEPT);
        loop(n, a+1, b+2, result+3);
        if (std::fetestexcept(FE_ALL_EXCEPT) != flags) return false;
        if (std::memcmp(result, reference, sizeof result)) return false;
    }
    if constexpr (std::is_same_v<T, U>) {
        // A forward overlap must preserve the dependency across iterations.
        std::memcpy(result, a, sizeof a);
        std::memcpy(reference, a, sizeof a);
        for (int i = 0; i < size-1; ++i) reference[i+1] = compare(reference[i], b[i]);
        loop(size-1, result, b, result+1);
        if (std::memcmp(result, reference, sizeof result)) return false;
    }
    return true;
}
int main() {
#define CHECK(name, T, U, op) if (!check(name, [](T a, T b) { return a op b; })) return 1;
    PREDICATES(CHECK)
    // Comparing in float would round the threshold down to 1.
    float a[65];
    double b[65], weights[65];
    int flags[65];
    for (int i = 0; i < 65; ++i) a[i] = i % 2 ? 1.f : 0x1.000002p0f, b[i] = i % 5 - 2.;
    threshold(65, a, flags);
    for (int i = 0; i < 65; ++i) if (flags[i] != i % 2) return 2;
    shared(65, b, flags, weights);
    for (int i = 0; i < 65; ++i) if (flags[i] != (b[i] > 0) || weights[i] != (b[i] > 0)) return 3;
}
EOF
"$c" --native-object -O3 -march=x86-64-v3 -ffp-contract=off -c loops.cpp -o loops.o
for f in f_eq f_ne f_lt f_le f_gt f_ge d_eq d_ne d_lt d_le d_gt d_ge; do
    objdump -d --disassemble="$f" loops.o > disassembly
    grep -Eq 'vcmp[a-z_]*p[sd].*%ymm' disassembly || { echo "no packed compare in $f"; exit 1; }
done
if grep -qw avx2 /proc/cpuinfo; then
    g++ -std=c++17 -O0 -ffp-contract=off check.cpp loops.o -o check
    ./check
    echo 'floating predicate lane checks passed'
else
    echo 'floating predicate compile checks passed (AVX2 runtime unavailable)'
fi
