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

pre='using M = decltype(^^int);'
cat >valid.cpp <<'EOF'
using M = decltype(^^int);
struct Record {
    M kind;
    consteval Record() : kind(^^char) {}
    consteval bool check() const { return kind == ^^char; }
    static int payload() { return 5; }
};
struct State : Record { int size() const { return 3; } };
static_assert(Record{}.check());
struct Plain { M info; Plain() = default; };
template<class T> struct Holder { T value; };
struct Decl { static const Holder<M> only_declared; };
struct Other { static constexpr M fixed = ^^int; };
extern constexpr M id = ^^short;
consteval int value(bool traverse) {
    if (traverse) {
        static M inaccessible = ^^void;
    }
    static constexpr M allowed = ^^char;
    return allowed == (^^char) && Other::fixed == (^^int) && id == (^^short);
}
static_assert(value(false) == 1);
struct V { virtual int n() { return 2; } };
struct D : V { M k; consteval int n() override { return 2; } };
int main() { return Record::payload() != 5; }
EOF
positive
reject 'extern constexpr M no_definition;'
reject 'static const M runtime_slot = ^^int;'
reject 'struct X { static M data; };'
reject 'struct X { static constexpr M data; };'
reject 'template<class T> struct Box { T v; }; struct X { static const Box<M> b; }; const Box<M> X::b{};'
reject 'struct X { M data; X(); };'
reject 'struct X { M data; int get() const { return 3; } };'
reject 'struct X { M data; int get() const = delete; };'
reject 'struct X { M data; constexpr M get() const { return data; } };'
reject 'struct X { static int get(M); };'
reject 'struct X { M data; }; struct Y : X {}; Y y;'
reject 'struct V { virtual consteval int n() {return 1;} }; struct D : V { int n() override {return 2;} };'
reject 'struct V { virtual int n() {return 1;} }; struct D : V { consteval int n() override {return 2;} };'
reject 'consteval int f(bool b) { if (b) {static M live = ^^void;} return 3; } static_assert(f(true)==3);'
reject 'constexpr auto bad = __builtin_bit_cast(unsigned long, ^^int);'
reject 'constexpr auto bad = __builtin_bit_cast(M, 0UL);'
reject 'struct X { int operator^^(int); };'
