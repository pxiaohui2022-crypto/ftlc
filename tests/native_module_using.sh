#!/bin/sh
set -eu
export LC_ALL=C
c=$(realpath "$(command -v "$1")")
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
cd "$d"
build() { "$c" -std=c++26 -fmodules "$@"; }

# Only the using-declarations escape the global module fragment. The
# final one must still resolve in its provider, even at the BMI boundary.
cat > api.hpp <<'EOF'
inline int value() { return 42; }
inline int other() { return 7; }
EOF
cat > named.cppm <<'EOF'
module;
#include "api.hpp"
#include <stdint.h>
#include <string.h>
export module named;
extern "C++" int twice(int x) { return 2*x; }
export using ::twice;
namespace api { export using ::memset; }
export using ::int16_t;
export namespace std { using ::int8_t; }
export using ::value;
EOF
cat > main.cpp <<'EOF'
import named;
using api::memset;
int main() {
    std::int8_t small=1;
    int16_t n=21;
    memset(&small,0,sizeof small);
    return small || value()!=42 || twice(n)!=42;
}
EOF
build -c named.cppm -o named.o
build main.cpp named.o -o run
./run
for decl in 'int n=other();' 'int8_t n;' 'std::int16_t n;' 'std::int32_t n;' \
            'using ::memset;' 'using ::memcpy;' 'void f(int* p){memset(p,0,sizeof *p);}'; do
    printf 'import named;\n%s\n' "$decl" > bad.cpp
    if build -c bad.cpp -o bad.o >err 2>&1; then echo "accepted $decl"; exit 1; fi
    grep -q 'error:' err || { cat err; exit 1; }
done
echo 'native module using tests passed'
