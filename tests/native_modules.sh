#!/bin/sh
# Usage: sh tests/native_modules.sh ./ftlc [g++-16]
# Each invocation starts a fresh compiler. No shared module cache or BMI format
# is assumed between the compiler under test and the optional reference.
set -eu
export LC_ALL=C
compiler=$(realpath "$(command -v "$1")")
if [ "$#" -gt 1 ]; then reference=$(realpath "$(command -v "$2")"); fi
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

compile() {
    "$c" -std=c++26 -fmodules "$@"
}

invisible() {
    cat > negative.cpp <<EOF
import $1;
int main() { return $2$3; }
EOF
    rc=0
    compile -c negative.cpp -o negative.o >negative.log 2>&1 || rc=$?
    if [ "$rc" -eq 0 ] || [ "$rc" -ge 128 ] || ! grep -q "error:.*$2" negative.log; then
        cat negative.log >&2
        echo "expected a name lookup error for $2 after import $1" >&2
        exit 1
    fi
}

check_modules() (
    c=$1
    mkdir "$2"
    cd "$2"
    cat > unit.cppm <<'EOF'
export module unit;
#define UNIT_BIAS 41
int hidden_offset(int x) { return x+UNIT_BIAS; }
export int offset(int x) { return hidden_offset(x); }
EOF
    cat > main.cpp <<'EOF'
import unit;
#ifdef UNIT_BIAS
#error module macros must not leak to importers
#endif
int main(int n, char**) { return offset(n)!=42; }
EOF
    compile -c unit.cppm -o unit.o
    compile main.cpp unit.o -o run
    ./run
    compile -c main.cpp -o main.o
    readelf -h unit.o | grep -q 'Type:.*REL'
    nm -g unit.o > unit.symbols
    nm -g main.o > main.symbols
    # The importer must reference the owning module's function, even when the
    # same spelling could be provided by a global-module definition.
    awk '$NF=="_ZW4unit6offseti" { print FILENAME, $(NF-1), $NF }' unit.symbols main.symbols > boundary
    printf '%s\n' 'unit.symbols T _ZW4unit6offseti' 'main.symbols U _ZW4unit6offseti' > expected
    diff -u expected boundary
    invisible unit hidden_offset '(0)'

    cat > pieces.cppm <<'EOF'
export module arithmetic:pieces;
export namespace parts {
    int twice(int x) { return 2*x; }
}
EOF
    cat > arithmetic.cppm <<'EOF'
export module arithmetic;
export import :pieces;
export int combined(int x) { return parts::twice(x)+2; }
EOF
    cat > partition.cpp <<'EOF'
import arithmetic;
int main() { return parts::twice(9)!=18 || combined(20)!=42; }
EOF
    compile -c pieces.cppm -o pieces.o
    compile -c arithmetic.cppm -o arithmetic.o
    compile partition.cpp arithmetic.o pieces.o -o partition
    ./partition

    cat > api.cppm <<'EOF'
export module api;
export namespace calc {
    int step(int);
}
EOF
    cat > impl.cpp <<'EOF'
module api;
namespace calc {
    int step(int x) { return x+1; }
}
EOF
    cat > client.cpp <<'EOF'
import api;
int main() { return calc::step(41)!=42; }
EOF
    compile -c api.cppm -o api.o
    compile -c impl.cpp -o impl.o
    compile client.cpp api.o impl.o -o client
    ./client

    cat > detail.cppm <<'EOF'
export module detail;
export int shift(int x) { return x+7; }
export constexpr int delta=35;
EOF
    cat > facade.cppm <<'EOF'
export module facade;
import detail;
export int adjusted(int x) { return shift(x); }
export template<class T> constexpr T shifted(T x) { return x+delta; }
export template<class T> constexpr T identity(T delta) { return delta; }
EOF
    cat > consumer.cpp <<'EOF'
import facade;
constexpr int delta=99;
static_assert(shifted(7)==42 && identity(7)==7);
int main() { return adjusted(35)!=42 || shifted(7)!=42 || delta!=99; }
EOF
    compile -c detail.cppm -o detail.o
    compile -c facade.cppm -o facade.o
    compile consumer.cpp facade.o detail.o -o consumer
    ./consumer
    invisible facade shift '(0)'
    invisible facade delta ''
    cat > promoted.cpp <<'EOF'
import facade;
import detail;
int main() { return delta!=35 || shifted(7)!=42; }
EOF
    compile promoted.cpp facade.o detail.o -o promoted
    ./promoted

    cat > values.cppm <<'EOF'
export module values;
constexpr int bias=12;
int increment(int x) { return x+1; }
export constexpr int square(int x) { return x*x; }
export template<class T> constexpr T biased(T x) { return x+bias; }
export template<class T> T step(T x) { return increment(x); }
export struct Point { int x; int y; };
export constexpr int factor=3;
export template<class T> constexpr T sum(T a, T b) { return a+b; }
EOF
    cat > use.cpp <<'EOF'
import values;
constexpr int bias=65;
int increment(int x) { return 10*x; }
static_assert(biased(30)==42 && bias==65);
static_assert(sum(2,3)==5 && factor==3);
int main(int n, char**) {
    Point p{6,8};
    return sum(p.x,p.y)*factor!=42 || step(41)!=42 || square(n+1)!=4;
}
EOF
    compile -c values.cppm -o values.o
    compile use.cpp values.o -o use
    ./use
)

check_modules "$compiler" "$work/test"
if [ "$#" -gt 1 ]; then
    check_modules "$reference" "$work/reference"
    diff -u "$work/reference/boundary" "$work/test/boundary"
fi
echo 'native module tests passed'
