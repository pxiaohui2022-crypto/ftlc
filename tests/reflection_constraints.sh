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
#include <meta>
#include <array>
#include <vector>
using std::meta::reflection_range;
using M = std::meta::info;
template<reflection_range R> constexpr int rank() { return 17; }
static_assert(rank<M[2]>() == 17);
static_assert(std::meta::reflection_range<const M(&)[3]>);
static_assert(reflection_range<std::initializer_list<M>>);
static_assert(reflection_range<std::array<M, 2>>);
static_assert(reflection_range<std::vector<M>>);
static_assert(!reflection_range<int[2]>);
static_assert(!reflection_range<std::vector<bool>>);
static_assert(!reflection_range<int>);
static_assert(std::meta::is_concept(^^std::meta::reflection_range));
struct Packet {
    int value;
    consteval static bool query(M m = ^^value) { return m == ^^value; }
    static int get(int key = later) { return key; }
    static int width(int key = sizeof(value)) { return key; }
    static int key(int Packet::*p = &Packet::value) { return Packet{13}.*p; }
    static constexpr int later = 7;
};
static_assert(Packet::query());
template<class T> concept HasMember = requires(T obj) { obj.value; };
template<HasMember T> int read(T obj) { return obj.value; }
int main() {
    return Packet::get() != 7 || Packet::width() != sizeof(int) || Packet::key() != 13 || read(Packet{29}) != 29;
}
EOF
positive
reject 'template<Missing T> int test();'
reject 'struct Box { int value; int f(int i = value); };'
reject 'int value; struct Box { int f(int i = value); int value; };'
reject 'struct Box { int value; int f(int i = [:^^value:]); };'
reject 'struct Box { int value; int f(int i = this->value); };'
reject 'struct Box { int f(int i = unknown()); };'
reject 'template<class T> concept Never = false;
template<Never T> constexpr bool test() { return true; }
static_assert(test<int>());'
pre='#include <meta>'
reject 'template<std::meta::reflection_range R> constexpr int get() {return 1;}
static_assert(get<long[3]>() == 1);'
reject 'static_assert(reflection_range<std::meta::info[2]>);'
reject 'static_assert(std::meta::reflection_range<int[2]>);'
