#!/bin/sh
set -eu
c=$(realpath "$1")
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
cd "$d"
cat > output.cpp <<'EOF'
#include <cstdio>
extern "C" int print_last(double x) { return std::printf("last=%.2f\n", x); }
int main() {
    int n = std::printf("a=%d b=%.2f %s\n", 3, 4.25f, "xyz");
    std::printf("n=%d\n", n);
    std::printf("%.1f %.1f %.1f %.1f %.1f %.1f %.1f %.1f %.1f %d\n",
                1.,2.,3.,4.,5.,6.,7.,8.,9.,10);
    return print_last(2.5) != 10;
}
EOF
c++ output.cpp -o ref
./ref > expected
for o in -O0 -O3; do
    "$c" --native-link "$o" output.cpp -o run
    ./run > actual
    cmp expected actual
done
echo 'native printf tests passed'
