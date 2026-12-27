#!/bin/sh
set -eu
c=$(realpath "$1")
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
cd "$d"
cat > constants.cpp <<'EOF'
#include <cmath>
namespace local {
constexpr double pow(double x, double y) { return x+y; }
}
inline constexpr double scale = 2.5 * 0.125 / std::pow(0.24, 3.0) / 1e3;
inline constexpr float cube = std::pow(-2.5f, 3.0f);
constexpr double root = std::pow(0.25, 0.5);
constexpr double reciprocal = std::pow(2., -3);
constexpr double minus_zero = std::pow(-0., 3.);
constexpr double custom = local::pow(3., 4.);
static_assert(std::pow(1.25, 3.) == 1.953125);
extern "C" void values(double* out) {
    out[0]=scale;
    out[1]=cube;
    out[2]=root;
    out[3]=reciprocal;
    out[4]=minus_zero;
    out[5]=custom;
}
EOF
cat > host.cpp <<'EOF'
#include <cmath>
#include <cstring>
extern "C" void values(double*);
int main() {
    constexpr double expected[] = {
        2.5 * 0.125 / std::pow(0.24, 3.0) / 1e3, -15.625, 0.5, 0.125, -0., 7.
    };
    double actual[6] = {};
    values(actual);
    return std::memcmp(expected, actual, sizeof(expected)) != 0;
}
EOF
cat > dynamic.cpp <<'EOF'
#include <cmath>
extern "C" double input();
namespace local { double pow(double, double); }
double x = std::pow(input(), 3.);
double y = input() + std::pow(2., 2.);
double z = local::pow(2., 3.);
extern "C" double get() { return x + y + z; }
EOF
cat > observe.cpp <<'EOF'
static int calls;
extern "C" double input() { ++calls; return 3.; }
namespace local { double pow(double a, double b) { ++calls; return a + b; } }
extern "C" double get();
int main() { return calls != 3 || get() != 39. || calls != 3; }
EOF
for opt in -O0 -O3; do
    "$c" --native-object -std=c++26 "$opt" -ffp-contract=off -c constants.cpp -o constants.o
    if nm -u constants.o | grep -Eq ' U powf?$'; then exit 1; fi
    "${CXX:-g++}" -std=c++26 -ffp-contract=off host.cpp constants.o -o check
    ./check
    "$c" --native-object -fnative-cxx -std=c++26 "$opt" -c dynamic.cpp -o dynamic.o
    "${CXX:-g++}" observe.cpp dynamic.o -lm -o observe
    ./observe
done
for init in 'constexpr double x = std::pow(-1., 0.5);' \
            'constexpr double x = std::pow(0., -2.);' \
            'constexpr double x = std::pow(1e300, 2.);'; do
    printf '#include <cmath>\nextern "C" double input();\n%s\nextern "C" double get(){ return x; }\n' "$init" > bad.cpp
    if "$c" --native-object -std=c++26 -c bad.cpp -o bad.o 2>err; then exit 1; fi
    grep -q 'constant expression' err
done
echo 'native constexpr pow tests passed'
