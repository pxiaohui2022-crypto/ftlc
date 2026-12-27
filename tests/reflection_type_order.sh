#!/bin/sh
set -eu
c=$(realpath "$1")
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
cd "$d"

cat >order.cpp <<'EOF'
#include <compare>
#include <meta>
#include <array>
struct X; struct Y;
using I = int;
using IA=int[2];
using Fn=int(int);
using NFn=int(int) noexcept;
template<class T> struct Box{};
namespace a{struct A{};} namespace b{struct A{};}
consteval bool check(std::meta::info a, std::meta::info b) {
    auto ab = std::meta::type_order(a,b);
    auto ba = std::meta::type_order(b,a);
    return (std::meta::is_same_type(a,b) ? (ab==0 && ba==0) : ((ab<0 && ba>0) || (ab>0 && ba<0)));
}
static_assert(check(^^int,^^const int));
static_assert(check(^^int,^^int&));
static_assert(check(^^int,^^const int&));
static_assert(check(^^int,^^I));
static_assert(check(^^X,^^Y));
static_assert(check(^^Fn,^^NFn));
static_assert(check(^^IA,^^int[3]));
static_assert(check(^^a::A,^^b::A));
static_assert(check(^^Box<a::A>,^^Box<b::A>));
static_assert(check(^^std::array<int,2>,^^std::array<int,3>));
static_assert(std::meta::type_order(^^I,^^int)==std::strong_ordering::equal);
static_assert(std::meta::type_order(^^int,^^long)==std::type_order_v<int,long>);
static_assert(std::meta::type_order(^^X,^^Y)==std::type_order<X,Y>::value);
static_assert(std::meta::type_order(^^a::A,^^b::A)==std::type_order<a::A,b::A>{}());
static_assert(std::type_order_v<int,int> == 0);
static_assert(std::type_order_v<int,const int> != 0);
int main(){return std::type_order_v<X,Y> == 0;}
EOF

cat >compare.cpp <<'EOF'
#include<compare>
template<int I> int call() {return I;}
template<auto F> struct FBox{};
namespace n1{int value;}
namespace n2{int value;}
using L = FBox<&call<1>>;
using R = FBox<&call<2>>;
static_assert(std::type_order_v<L,R> != 0);
static_assert(std::type_order_v<FBox<&n1::value>,FBox<&n2::value>> != 0);
static_assert(std::type_order<int,long>{}() == std::type_order_v<int,long>);
static_assert(std::type_order<int,long>::value == std::type_order_v<int,long>);
int main(){return std::type_order<int,int>{}()!=std::strong_ordering::equal;}
EOF

# First instantiation order can differ between translation units. Compare
# independently compiled programs, allowing each compiler its own order.
cat >first.cpp <<'EOF'
#include <compare>
#include <cstdio>
int x, y;
template<auto P> struct Object {};
template<template<class> class T> struct Tpl {};
namespace a { template<class T> struct M {}; }
namespace b { template<class T> struct M {}; }
using A = Object<&x>;
using B = Object<&y>;
using C = Tpl<a::M>;
using D = Tpl<b::M>;
static_assert(std::type_order_v<A,B> != 0);
static_assert(std::type_order_v<C,D> != 0);
int main() {
    std::printf("%d %d\n", std::type_order_v<A,B> < 0, std::type_order_v<C,D> < 0);
}
EOF
sed '/^using A/i\
using First = Object<\&y>; using Second = Tpl<b::M>;' first.cpp >second.cpp

for compiler in "$c" ${REFLECTION_CXX:+"$REFLECTION_CXX"}; do
    "$compiler" -std=c++26 -freflection -O3 -Werror order.cpp -o run
    ./run
    for source in compare first second; do
        "$compiler" -std=c++26 -O3 -Werror "$source.cpp" -o run
        ./run >"$source.out"
    done
    cmp first.out second.out
    cat >bad.cpp <<'EOF'
#include <meta>
struct S { int n; };
constexpr auto bad = std::meta::type_order(^^int, ^^S::n);
EOF
    if "$compiler" -std=c++26 -freflection -fsyntax-only bad.cpp >err 2>&1; then
        echo 'accepted type ordering of a data member' >&2
        exit 1
    fi
    grep -q 'error:' err || { cat err >&2; exit 1; }
done

for spec in 'template<> struct std::type_order<int,U>{};' 'template<class T> struct std::type_order<T,U>{};'; do
    printf '%s\n' '#include <compare>' 'struct U {};' "$spec" >bad.cpp
    if "$c" -std=c++26 -fsyntax-only bad.cpp >err 2>&1; then
        echo 'accepted a prohibited std::type_order specialization' >&2
        exit 1
    fi
    grep -q 'error:' err || { cat err >&2; exit 1; }
done
echo 'reflection type ordering tests passed'
