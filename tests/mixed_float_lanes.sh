#!/bin/sh
set -eu
c=$(realpath "$1")
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
cd "$d"
cat > loops.cpp <<'EOF'
extern "C" void widen(int n, const float* x, double* y) {
    for (int i = 0; i < n; ++i) y[i] = x[i];
}
extern "C" void narrow(int n, const double* x, float* y) {
    for (int i = 0; i < n; ++i) y[i] = static_cast<float>(x[i]);
}
extern "C" void product(int n, const float* x, const double* a, double* y) {
    for (int i = 0; i < n; ++i) y[i] = x[i] * a[i];
}
extern "C" void scale(int n, const double* x, const double* a, float* y) {
    for (int i = 0; i < n; ++i) y[i] = static_cast<float>(x[i] * a[i]);
}
extern "C" void roundtrip(int n, const double* x, float* y, double* z) {
    for (int i = 0; i < n; ++i) {
        float r = static_cast<float>(x[i]);
        y[i] = r;
        z[i] = r;
    }
}
EOF
cat > check.cpp <<'EOF'
#include <cmath>
#include <cstring>
extern "C" void widen(int, const float*, double*);
extern "C" void narrow(int, const double*, float*);
extern "C" void product(int, const float*, const double*, double*);
extern "C" void scale(int, const double*, const double*, float*);
extern "C" void roundtrip(int, const double*, float*, double*);
int main() {
    constexpr int size = 160;
    double x[size], a[size], y[size], ref[size];
    float f[size], z[size], expected[size];
    double cases[] = {0., -0., 0x1p-149, -0x1p-149, 0x1p-150, 0x1.fffffep127,
                      1. + 0x1p-24, 1. + 0x1.000001p-24, INFINITY, -INFINITY, NAN};
    for (int i = 0; i < size; ++i) {
        x[i] = cases[i % 11];
        f[i] = float(x[i]);
        a[i] = (i % 13 + 1) / 16.;
    }
    for (int n = 0; n <= 137; ++n) {
        for (int j = 0; j < size; ++j) y[j] = ref[j] = z[j] = expected[j] = 3;
        for (int i = 0; i < n; ++i) ref[i+3] = f[i+1];
        widen(n, f+1, y+3);
        if (std::memcmp(y, ref, sizeof y)) return 1;
        for (int i = 0; i < n; ++i) expected[i+1] = float(x[i+3]);
        narrow(n, x+3, z+1);
        if (std::memcmp(z, expected, sizeof z)) return 2;
        for (int i = 0; i < n; ++i) expected[i+1] = float(x[i+3] * a[i]);
        scale(n, x+3, a, z+1);
        if (std::memcmp(z, expected, sizeof z)) return 3;
        for (int i = 0; i < n; ++i) {
            expected[i+1] = float(x[i]);
            ref[i+3] = expected[i+1];
        }
        roundtrip(n, x, z+1, y+3);
        if (std::memcmp(z, expected, sizeof z) || std::memcmp(y, ref, sizeof y)) return 4;
    }
    // Overlapping double streams carry a dependence across iterations.
    for (int i = 0; i < size; ++i) f[i] = 1 + (i % 5) * 0.125f, y[i] = ref[i] = 1;
    for (int i = 0; i < size-1; ++i) ref[i+1] = f[i] * ref[i];
    product(size-1, f, y, y+1);
    return std::memcmp(y, ref, sizeof y) != 0;
}
EOF
"$c" --native-object -O3 -march=x86-64-v3 -ffp-contract=off -c loops.cpp -o loops.o
objdump -d loops.o > disassembly
grep -q vcvtps2pd disassembly
grep -q vcvtpd2ps disassembly
if grep -qw avx2 /proc/cpuinfo; then
    g++ -std=c++17 -O0 -ffp-contract=off check.cpp loops.o -o check
    ./check
    echo 'mixed float lane checks passed'
else
    echo 'mixed float lane compile checks passed (AVX2 runtime unavailable)'
fi
