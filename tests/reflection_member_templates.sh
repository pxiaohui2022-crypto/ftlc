#!/bin/sh
set -eu
ulimit -c 0
c=$(realpath "$1")
host=${REFLECTION_CXX:-}
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
cd "$d"
flags='-std=c++26 -freflection'

positive() {
    for opt in -O0 -O3; do
        "$c" $flags -Werror=static-assert-unchecked "$opt" valid.cpp -o app
        ./app
        "$c" $flags -Werror=static-assert-unchecked --native-link -fnative-cxx "$opt" -c valid.cpp -o valid.o
        "${CXX:-g++}" valid.o -o app
        ./app
        if test -n "$host"; then
            "$host" $flags "$opt" valid.cpp -o ref
            ./ref
        fi
    done
}

reject() {
    printf '%s\n' "$pre" "$1" >invalid.cpp
    for cc in "$c" "$host"; do
        test -n "$cc" || continue
        if "$cc" $flags -c invalid.cpp -o invalid.o >err 2>&1; then
            echo "$cc accepted $1" >&2
            exit 1
        fi
        if ! grep -q 'error:' err || grep -qi 'internal compiler error\|internal:' err; then
            cat invalid.cpp err >&2
            exit 1
        fi
    done
}

cat >valid.cpp <<'EOF'
namespace domain {
    constexpr int position = 1;
    constexpr auto rp = ^^position;
}
constexpr int values[]{7, 11, 13};
static_assert(values[::domain::position] == 11);
static_assert([:::domain::rp:] == 1);
static_assert(values[[:domain::rp:]] == 11);
struct Source {
    template<int K> static constexpr int coefficient = 2 * K;
    int operator[:>(int i) const {return values[i];}
};
struct Child : Source {};
struct Overlay : Source {
    template<int K> static constexpr int coefficient = 3 * K;
};
template<class T> constexpr int factor(T object) {
    return object.template coefficient<7>;
}
static_assert(factor(Child{}) == 14);
static_assert(factor(Overlay{}) == 21);
constexpr Overlay overlay{};
static_assert(overlay.template [:^^Source::coefficient:]<7> == 14);
static_assert(overlay.coefficient<7> == 21);
static int calls;
Source get() { ++calls; return {}; }
int main() {
    if (get().coefficient<9> != 18 || calls != 1) return 1;
    if (get().template [:^^Source::coefficient:]<9> != 18 || calls != 2) return 2;
    return get()[::domain::position] != 11 || calls != 3;
}
EOF
positive
pre='template<int K> struct Holder { template<int N> static constexpr int x = K+N; };'
reject 'static_assert(Holder<1>{}.x<2> == 4);'
reject 'struct Left : Holder<1> {}; struct Right : Holder<2> {};
struct Both : Left,Right {}; int f() {return Both{}.x<3>;}'
reject 'struct Hidden { private: template<int N> static constexpr int field = N; };
int f() { return Hidden{}.field<3>; }'
reject 'static_assert(unknown_query(42));'
