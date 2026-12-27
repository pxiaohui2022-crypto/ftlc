#!/bin/sh
# Usage: sh tests/x64_fp_broadcast.sh ./build/stage1
set -eu
c=$(realpath "$1")
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
cd "$d"
cat > fill.cpp <<'EOF'
extern "C" void fill64(double a, double* p, int n) {
    for (int i=0; i<n; ++i) p[i] = a;
    p[n] = a + 1.;
}
extern "C" void fill32(float a, float* p, int n) {
    for (int i=0; i<n; ++i) p[i] = a;
    p[n] = a + 1.f;
}
extern "C" void constant64(double* p, int n) {
    for (int i=0; i<n; ++i) p[i] = 1.375;
}
extern "C" void constant32(float* p, int n) {
    for (int i=0; i<n; ++i) p[i] = -1.375f;
}
EOF
cat > check.c <<'EOF'
#include <math.h>
#include <string.h>
void fill64(double, double*, int);
void fill32(float, float*, int);
void constant64(double*, int);
void constant32(float*, int);
int main(void) {
    const double values[] = {0., -0., -2.5, 1.125, INFINITY, -INFINITY, NAN};
    double a[68];
    float b[68];
    for (int n=0; n<=65; ++n) {
        a[n+1] = b[n+1] = 17;
        for (int k=0; k<7; ++k) {
            double x = values[k];
            float y = (float)x;
            fill64(x, a, n);
            fill32(y, b, n);
            for (int i=0; i<n; ++i)
                if (memcmp(a+i, &x, sizeof x) || memcmp(b+i, &y, sizeof y)) return 1;
            if (isnan(x) ? (!isnan(a[n]) || !isnan(b[n])) : (a[n]!=x+1. || b[n]!=y+1.f)) return 2;
            if (a[n+1]!=17 || b[n+1]!=17) return 3;
        }
        constant64(a, n);
        constant32(b, n);
        for (int i=0; i<n; ++i) if (a[i]!=1.375 || b[i]!=-1.375f) return 4;
        if (!isnan(a[n]) || !isnan(b[n])) return 5;
    }
}
EOF
for isa in sse avx avx2; do
    case "$isa" in
        sse) set -- -march=x86-64 ;;
        avx) set -- -mavx -mno-avx2 ;;
        avx2) set -- -mavx2 ;;
    esac
    "$c" --native-object -O3 "$@" -c fill.cpp -o fill.o
    if [ "$isa" = avx2 ]; then
        objdump -d -M intel --no-show-raw-insn fill.o > dump
        # Constant broadcasts can use a scalar memory operand directly.
        grep -Eq 'vbroadcastsd +ymm[0-9]+,QWORD PTR' dump
        grep -Eq 'vbroadcastss +ymm[0-9]+,DWORD PTR' dump
        if grep -Eq 'vmovaps +ymm[0-9]+,ymm[0-9]+' dump; then exit 1; fi
    fi
    if [ "$isa" = sse ] || grep -qw "$isa" /proc/cpuinfo; then
        cc check.c fill.o -o check
        ./check
    fi
done
echo 'x86-64 floating-point broadcast tests passed'
