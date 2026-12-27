#!/bin/sh
set -eu
export LC_ALL=C
c=$(realpath "$(command -v "$1")")
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
cd "$d"
build() { "$c" -std=c++26 -fmodules "$@"; }

cat > ints.cppm <<'EOF'
export module ints;
int pick(float) { return 9; }
export int pick(int) { return 1; }
export template<class T> int fallback(T) { return 3; }
export namespace lib { int rank(int) { return 1; } }
EOF
cat > doubles.cppm <<'EOF'
export module doubles;
export int pick(double) { return 2; }
export int fallback(double) { return 4; }
export namespace lib { int rank(double) { return 2; } }
EOF
build -c ints.cppm -o ints.o
build -c doubles.cppm -o doubles.o
for order in forward reverse reexport; do
    echo 'export module facade;' > facade.cppm
    case "$order" in
        forward) printf '%s\n' 'import ints;' 'import doubles;' ;;
        reverse) printf '%s\n' 'import doubles;' 'import ints;' ;;
        reexport) printf '%s\n' 'export import ints;' 'import doubles;' ;;
    esac >> facade.cppm
    cat >> facade.cppm <<'EOF'
export template<class T> int select(T x) { return pick(x); }
export template<class T> int qualified(T x) { return ::pick(x); }
export template<class T> int member(T x) { return lib::rank(x); }
export template<class T> int choose(T x) { return fallback(x); }
namespace local { int bias(int n) { return n+1; } }
export namespace local {
    template<class T> int adjust(T x) { return bias(x); }
}
EOF
    build -c facade.cppm -o facade.o
    for mode in hidden promote; do
        echo 'import facade;' > main.cpp
        if [ "$mode" = promote ]; then echo 'import ints;' >> main.cpp; fi
        cat >> main.cpp <<'EOF'
int pick(float) { return 8; }
namespace local { int bias(int n) { return n+7; } }
int main() {
    if (select(1)!=1 || select(1.5)!=2) return 1;
    if (qualified(1)!=1 || qualified(1.5)!=2) return 2;
    if (member(1)!=1 || member(1.5)!=2) return 3;
    if (select(1.0f)!=2 || pick(1.0f)!=8) return 4;
    if (local::adjust(41)!=42 || local::bias(41)!=48) return 5;
    if (choose(1)!=3 || choose(1.5)!=4) return 6;
}
EOF
        build main.cpp facade.o ints.o doubles.o -o run
        ./run
    done
    cat > bad.cpp <<'EOF'
import facade;
int main() { return local::bias(41); }
EOF
    if build -c bad.cpp -o bad.o > err 2>&1; then exit 1; fi
    grep -q 'error:.*bias' err
done
echo 'native module lookup tests passed'
