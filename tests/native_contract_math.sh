#!/bin/sh
set -eu
ulimit -c 0
c=$(realpath "$(command -v "$1")")
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
cd "$d"
cat > fp.cpp <<'EOF'
#include <cmath>
static double check(double x) pre(std::isfinite(x)) post(r:std::isfinite(r)) {
    contract_assert(!std::signbit(x) && !std::isnan(x) && !std::isinf(x));
    return x == 0 ? __builtin_huge_val() : x;
}
int main(int n, char**) {
    double x = n == 1 ? 2.0 : n == 2 ? __builtin_huge_val() :
               n == 3 ? __builtin_nan("") : n == 4 ? -1.0 : 0.0;
    return check(x) == 42;
}
EOF
build() {
    if [ "${HOST_CXX:-0}" = 0 ]; then set -- --native-link -fnative-cxx "$@"; fi
    "$c" "$@" -std=c++26 -fcontracts
}
for o in -O0 -O3; do
    for sem in enforce observe; do
        build "$o" "-fcontract-evaluation-semantic=$sem" fp.cpp -o check
        ./check 2>err
        test ! -s err
        set --
        for kind in pre pre assert post; do
            set -- "$@" x
            rc=0
            ./check "$@" 2>err || rc=$?
            if [ "$sem" = enforce ]; then test "$rc" = 134; else test "$rc" = 0; fi
            grep -q "assertion_kind: $kind, semantic: $sem" err
        done
    done
done
if [ "${HOST_CXX:-0}" = 0 ]; then
    for e in 'std::isfinite(arg(n))' 'local::isfinite(n)' 'std::isfinite(double(n)) && local::isfinite(n)'; do
        cat > unsafe.cpp <<EOF
#include <cmath>
namespace local { static bool isfinite(double x) noexcept(false) { if (x > 0) throw 9; return false; } }
static double arg(int x) { if (x > 0) throw 9; return x; }
int main(int n, char**) { contract_assert($e); }
EOF
        if build -O3 -fcontract-evaluation-semantic=enforce unsafe.cpp -o check 2>err; then exit 1; fi
        grep -q 'potentially throwing contract predicates' err
    done
fi
echo 'native math contracts passed'
