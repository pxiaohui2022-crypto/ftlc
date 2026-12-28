#!/bin/sh
set -eu
export LC_ALL=C
c=$(realpath "$(command -v "$1")")
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
cd "$d"
build() { "$c" -std=c++26 -fmodules "$@"; }
cat > shared.hpp <<'EOF'
#define OFFSET 35
inline constexpr int delta=OFFSET;
inline int counter=7;
struct Number { int value; };
inline int twice(int x) { return x*2; }
EOF
cat > api.cppm <<'EOF'
module;
#include "shared.hpp"
export module api;
export int consume(const Number& v) { return twice(v.value); }
export template<class T> constexpr T shifted(T x) { return x+delta; }
export int* provider_address() { return &counter; }
export template<class T> int* imported_address(T) { return &counter; }
EOF
build -c api.cppm -o api.o
nm -g api.o | grep -q ' T _ZW3api7consumeRK6Number$'
cat > client.cpp <<'EOF'
import api;
#ifdef OFFSET
#error global module macros are private
#endif
static_assert(shifted(7)==42);
int main() { return shifted(7)!=42; }
EOF
build client.cpp api.o -o run
./run
for order in before after; do
    case "$order" in
        before) printf '%s\n' '#include "shared.hpp"' 'import api;' ;;
        after) printf '%s\n' 'import api;' '#include "shared.hpp"' ;;
    esac > client.cpp
    cat >> client.cpp <<'EOF'
int main() {
    Number n{21};
    if (provider_address()!=&counter || imported_address(0)!=&counter) return 1;
    *imported_address(0)=42;
    return counter!=42 || *provider_address()!=42 || consume(n)!=42 || shifted(7)!=42;
}
EOF
    build -c client.cpp -o client.o
    nm -g client.o | grep -q ' U _ZW3api7consumeRK6Number$'
    build client.o api.o -o run
    ./run
done
for expr in 'delta' 'counter' 'twice(0)' 'sizeof(Number)'; do
    printf '%s\n' 'import api;' "int main() { return $expr; }" > bad.cpp
    if build -c bad.cpp -o bad.o >err 2>&1; then exit 1; fi
    grep -Eq 'error:.*(delta|counter|twice|Number)' err
done
echo 'inline int counter=8;
import api;' > conflict.cpp
if build -c conflict.cpp -o conflict.o >err 2>&1; then exit 1; fi
grep -q 'conflicting global module definitions' err
cat > different.cpp <<'EOF'
struct Number { double value; };
import api;
int main() { Number n{21}; return consume(n); }
EOF
if build -c different.cpp -o different.o >err 2>&1; then exit 1; fi
grep -q 'conflicting global module definitions' err
echo 'native global module fragment tests passed'
