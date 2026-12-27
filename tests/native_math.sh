#!/bin/sh
set -eu
c=$(realpath "$1")
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
cd "$d"
cxx=${CXX:-c++}
cat > kernel.cpp <<'EOF'
#include <cmath>
namespace local { double sin(double x) { return x + 31; } }
extern "C" void KERNEL(T x, T y, T z, T* out) {
    out[0] = std::sin(x);
    out[1] = std::cos(y);
    out[2] = std::exp(x);
    out[3] = std::log(x);
    out[4] = std::log1p(x);
    out[5] = std::expm1(x);
    out[6] = std::erf(x);
    out[7] = std::erfc(x);
    out[8] = std::sinh(x);
    out[9] = std::cosh(x);
    out[10] = std::tanh(x);
    out[11] = std::ceil(x);
    out[12] = std::floor(x);
    out[13] = std::atan2(x, y);
    out[14] = std::pow(x, y);
    out[15] = std::hypot(x, y);
    out[16] = std::fma(x, y, z);
    out[17] = local::sin(x);
}
EOF
cat > check.cpp <<'EOF'
#include <cmath>
#include <cstdio>
#include <limits>
extern "C" void native(T, T, T, T*);
extern "C" void reference(T, T, T, T*);
int main() {
    using L = std::numeric_limits<T>;
    T values[] = {T(0), T(-0.0), T(1), T(-1), T(-0.75), T(0.125), T(2), T(1) + L::epsilon(),
                  T(1) - L::epsilon(), L::denorm_min(), L::min(), L::max(), L::infinity(),
                  -L::infinity(), L::quiet_NaN()};
    for (T x : values) for (T y : values) {
        T a[18] = {}, b[18] = {};
        native(x, y, -1, a);
        reference(x, y, -1, b);
        for (int i = 0; i < 18; ++i) {
            if (std::isnan(a[i]) && std::isnan(b[i])) continue;
            if (a[i] == b[i] && std::signbit(a[i]) == std::signbit(b[i])) continue;
            std::fprintf(stderr, "operation %d (%a, %a) got %a, expected %a\n", i, x, y, a[i], b[i]);
            return 1;
        }
    }
}
EOF
for type in float double; do
    "$cxx" -O2 -fno-builtin -ffp-contract=off -DT=$type -DKERNEL=reference -c kernel.cpp -o ref.o
    for opt in -O0 -O3; do
        "$c" --native-link "$opt" -fPIC -ffp-contract=off -DT=$type -DKERNEL=native \
            -shared -Wl,-z,defs,-z,text kernel.cpp -lm -o libkernel.so
        suffix=
        if [ "$type" = float ]; then suffix=f; fi
        # FMA may lower directly to a hardware instruction under optimization.
        for func in sin hypot; do
            nm -D libkernel.so | grep -Eq " U ${func}${suffix}(@|$)"
        done
        "$cxx" -DT=$type check.cpp ref.o -L. -lkernel '-Wl,-rpath,$ORIGIN' -lm -o check
        ./check
    done
done
cat > rounding.cpp <<'EOF'
#include <cmath>
extern "C" void rounded(T x, long long* r) {
    r[0]=std::llround(x); r[1]=std::lround(x);
    r[2]=std::lrint(x); r[3]=std::llrint(x);
}
EOF
cat > modes.cpp <<'EOF'
#include <cfenv>
#include <cmath>
#include <initializer_list>
extern "C" void rounded(T, long long*);
int main(){
    for(int mode: {FE_TONEAREST, FE_DOWNWARD, FE_UPWARD, FE_TOWARDZERO}){
        if(std::fesetround(mode))return 1;
        for(T x:{T(-2.5), T(-0.5), T(0.5), T(3.25), T(4294967296LL)}) {
            long long r[4];
            rounded(x,r);
            if(r[0]!=std::llround(x) || r[1]!=std::lround(x) ||
               r[2]!=std::lrint(x) || r[3]!=std::llrint(x))return 2;
        }
    }
}
EOF
for type in float double; do
    "$cxx" -DT=$type -fno-builtin -c modes.cpp -o modes.o
    for opt in -O0 -O3; do
        "$c" --native-link "$opt" -DT=$type rounding.cpp modes.o -o modes
        ./modes
    done
done
