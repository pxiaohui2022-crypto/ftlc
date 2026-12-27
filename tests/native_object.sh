#!/bin/sh
# Usage: sh tests/native_object.sh ./build/stage1
set -eu
cc=$(realpath "$1")
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
cd "$d"
cat >kernel.cpp <<'EOF'
extern "C" double external_dot(int, const double*, const double*);
template<class T> T weight(T x) { return x * 1.25; }
extern "C" double weighted(const double* a, const double* b) {
    return weight(external_dot(3, a, b));
}
extern "C" const char* label() { return "native"; }
extern "C" int sum8(int a, int b, int c, int d, int e, int f, int g, int h) {
    return a + b + c + d + e + f + g + h;
}
EOF
cat >dot.c <<'EOF'
double external_dot(int n, const double* a, const double* b) {
    double s = 0;
    for (int i = 0; i < n; ++i) s += a[i] * b[i];
    return s;
}
EOF
cat >host.c <<'EOF'
#include <string.h>
double weighted(const double*, const double*);
const char* label(void);
int sum8(int,int,int,int,int,int,int,int);
int main(void) {
    double x[] = {2, 3, 4}, y[] = {7, 11, 13};
    return weighted(x,y) != 123.75 || strcmp(label(), "native") || sum8(1,2,3,4,5,6,7,8) != 36;
}
EOF
"$cc" -c kernel.cpp -o source.o
readelf -SW source.o | grep -q '\.ftlc\.tu'
for opt in -O0 -O3; do
    "$cc" --native-object "$opt" -c kernel.cpp -o kernel.o
    readelf -rW kernel.o | grep -q 'R_X86_64_PLT32 .*external_dot'
    cc -fPIC -shared -Wl,-z,defs,-z,text kernel.o dot.c -o libkernel.so
    cc host.c -L. -lkernel -Wl,-rpath,'$ORIGIN' -o check
    ./check
    "$cc" --native-object "$opt" dot.c -o dot.o
    ar rcs libdot.a dot.o
    cc host.c kernel.o libdot.a -o archive
    ./archive
done
reject() {
    printf '%s\n' "$1" >bad.cpp
    if "$cc" --native-object bad.cpp -o bad.o 2>err; then exit 1; fi
    grep -q -- "$2" err
}
reject 'int f() { return 0; }' 'no C-linkage'
reject 'extern "C" int f(int a, ...) { return a; }' 'unsupported C ABI'
reject 'struct S { int x:4; }; extern "C" S f(S a) { return a; }' 'unsupported C ABI'
reject 'extern "C" int f(int (*op)(int, ...)) { return op(1, 2); }' 'unsupported callback'
reject 'extern "C" void f(int *x) {
#pragma omp parallel for
    for (int j = 0; j < 3; ++j) x[j]++;
}' 'OpenMP directives'
reject 'int init(); thread_local int n=init(); extern "C" int f() { return ++n; }' 'TLS'
cat > classify.cpp <<'EOF'
#include <cmath>
extern "C" int classify(double x) {
    return !!std::isfinite(x) + 2*!!std::isnormal(x) + 4*!!std::isnan(x)
         + 8*!!std::isinf(x) + 16*!!std::signbit(x);
}
EOF
cat > check_class.c <<'EOF'
#include <math.h>
#include <float.h>
extern int classify(double);
int main(void) {
    const double values[] = {0., -0., DBL_TRUE_MIN, DBL_MIN, -DBL_MAX, INFINITY, -INFINITY, NAN, -NAN};
    for (int i = 0; i < 9; ++i) {
        double x = values[i];
        int ref = !!isfinite(x) + 2*!!isnormal(x) + 4*!!isnan(x) + 8*!!isinf(x) + 16*!!signbit(x);
        if (classify(x) != ref) return i+1;
    }
    return 0;
}
EOF
for opt in -O0 -O3; do
    "$cc" --native-object "$opt" -c classify.cpp -o classify.o
    if nm -g classify.o | grep -Eq ' (isfinite|isinf|isnan|isnormal|signbit)$'; then exit 1; fi
    cc check_class.c classify.o -o check_class
    ./check_class
done
echo 'native object tests passed'
