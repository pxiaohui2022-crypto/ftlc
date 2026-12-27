#!/bin/sh
# Optional second argument runs the same language tests with GCC 16.
set -eu
export LC_ALL=C
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
build() { "$c" -std=c++26 -fmodules "$@"; }
header() { build -fmodule-header -x c++-header "$@"; }
reject() {
    pat=$1
    shift
    rc=0
    build "$@" >err 2>&1 || rc=$?
    test "$rc" -gt 0 && test "$rc" -lt 128 && grep -q "$pat" err || { cat err; exit 1; }
}
graph() (
    c=$(realpath "$(command -v "$1")")
    mkdir "$d/$2"
    cd "$d/$2"
    cat >leaf.hpp <<'EOF'
#define BASE 35
inline constexpr int base(int n) { return BASE+n; }
struct Item { int n; };
EOF
    cat >left.hpp <<'EOF'
inline constexpr int offset = 0;
#define WHICH "leaf.hpp"
import WHICH;
#if BASE != 35
#error missing imported macro
#endif
#define DELTA 7
inline constexpr int left(Item x) { return base(x.n+offset); }
EOF
    cat >right.hpp <<'EOF'
export import "leaf.hpp";
inline constexpr int right(Item x) { return base(x.n+1); }
EOF
    cat >api.cppm <<'EOF'
export module api;
import "left.hpp";
export template<class T> constexpr int calc(T n) { return base(n); }
export int call(int);
EOF
    cat >impl.cpp <<'EOF'
module api;
#ifdef BASE
#error named import leaked macros
#endif
int call(int n) { return base(n); }
EOF
    cat >bridge.hpp <<'EOF'
import api;
import "left.hpp";
export import "right.hpp";
inline constexpr int via(int x) { return calc(x); }
EOF
    cat >pub.cppm <<'EOF'
export module pub [[vendor::tag]];
export import "bridge.hpp" [[vendor::tag(1)]];
#if BASE != 35 || DELTA != 7
#error transitive macros missing
#endif
EOF
    header leaf.hpp
    header left.hpp
    header right.hpp
    build -c api.cppm -o api.o
    build -c impl.cpp -o impl.o
    header bridge.hpp
    build -c pub.cppm -o pub.o
    cat >bad.cpp <<'EOF'
import api;
int main() { return base(7); }
EOF
    reject 'base' -c bad.cpp -o bad.o
    cat >direct.cpp <<'EOF'
import api;
import "bridge.hpp";
#if BASE != 35 || DELTA != 7
#error direct import must expose nested macros
#endif
int main() { Item i{DELTA}; return via(7)!=42 || left(i)!=42 || right(i)!=43 || call(7)!=42; }
EOF
    build direct.cpp api.o impl.o -o direct
    ./direct
    cat >main.cpp <<'EOF'
import pub [[vendor::tag]];
#if defined(BASE) || defined(DELTA)
#error header macros escaped a named module
#endif
int main() { Item i{7}; return calc(7)!=42 || via(7)!=42 || left(i)!=42 || right(i)!=43 || call(7)!=42; }
EOF
    build -MD -MF main.d -c main.cpp -o main.o
    build main.o api.o pub.o impl.o -o run
    ./run
    if [ "$2" = native ]; then
        for f in .ftlc-modules/*.fmi; do grep -Fq "$f" main.d; done
        sed 's/35/34/' leaf.hpp >new
        mv new leaf.hpp
        header leaf.hpp
        reject 'stale module' -c main.cpp -o stale.o
        reject 'stale module' -c direct.cpp -o stale.o
        echo '#define FLAG 42
inline constexpr int result = FLAG;' >'custom name.hpp'
        header -o custom.fmi 'custom name.hpp'
        echo 'export module custom;
export import "custom name.hpp";' > custom.cppm
        build '-fmodule-file=custom name.hpp=custom.fmi' -c custom.cppm -o custom.o
        echo 'import custom;
int main(){ return result!=42; }' > app.cpp
        reject 'compiled interface' -c app.cpp -o app.o
        build '-fmodule-file=custom name.hpp=custom.fmi' app.cpp custom.o -o app
        ./app
    fi
)
graph "$1" native
if [ "$#" -gt 1 ]; then graph "$2" reference; fi
echo 'native module graph tests passed'
