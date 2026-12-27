#!/bin/sh
set -eu
c=$(realpath "$1")
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
cd "$d"

cat >sub.cpp <<'EOF'
#include <meta>
#include <array>
#include <type_traits>
template<class T, unsigned N=4> struct Block {T x[N];};
template<class... T> struct Pack {};
template<int... N> struct Seq {};
template<class T> requires (sizeof(T)>1) struct Wide{};
template<class T> using Ptr = T*;
template<class T> using Inner = typename T::type;
struct WithType {using type=char;};
template<auto Value> struct Constant{};
template<class T,T Value> struct Typed{};
template<template<class...> class Q, class... T> struct Bind{};
consteval std::meta::info make_block(std::meta::info t,int n) {
    return std::meta::substitute(^^Block,{t,std::meta::reflect_constant(n)});
}
constexpr auto b = make_block(^^double,3);
static_assert(b == ^^Block<double,3>);
static_assert(std::meta::substitute(^^Block,{^^int}) == ^^Block<int,4>);
static_assert(std::meta::can_substitute(^^Block,{^^int}));
static_assert(!std::meta::can_substitute(^^Block,{}));
static_assert(!std::meta::can_substitute(^^Block,{^^int,^^int}));
static_assert(!std::meta::can_substitute(^^Block,{^^int,std::meta::reflect_constant(-1)}));
static_assert(!std::meta::can_substitute(^^Block,{^^int,std::meta::reflect_constant(3),^^int}));
static_assert(!std::meta::can_substitute(^^Block,{std::meta::reflect_constant(1)}));
static_assert(std::meta::can_substitute(^^Wide,{^^int}));
static_assert(!std::meta::can_substitute(^^Wide,{^^char}));
static_assert(std::meta::can_substitute(^^Inner,{^^WithType}));
static_assert(!std::meta::can_substitute(^^Inner,{^^int}));
static_assert(std::meta::substitute(^^Pack,{^^int,^^double})==^^Pack<int,double>);
static_assert(std::meta::substitute(^^Pack,{})==^^Pack<>);
static_assert(std::meta::substitute(^^Seq,{std::meta::reflect_constant(1),std::meta::reflect_constant(2)})==^^Seq<1,2>);
static_assert(std::meta::substitute(^^Bind,{^^Pack,^^char}) == ^^Bind<Pack,char>);
static_assert(std::meta::substitute(^^Constant,{std::meta::reflect_constant(5u)})==^^Constant<5u>);
static_assert(std::meta::substitute(^^Typed,{^^int,std::meta::reflect_constant(9)})==^^Typed<int,9>);
static_assert(std::meta::substitute(^^std::array,{^^long,std::meta::reflect_constant(5)})==^^std::array<long,5>);
static_assert(std::meta::substitute(std::meta::template_of(b),std::meta::template_arguments_of(b))==b);
static_assert(std::meta::is_alias_template(^^Ptr));
static_assert(std::meta::is_class_template(^^Block));
static_assert(!std::meta::is_class_template(^^Ptr));
static_assert(std::meta::substitute(^^Ptr,{^^int})==^^Ptr<int>);
static_assert(std::meta::dealias(std::meta::substitute(^^Ptr,{^^int}))==^^int*);
constexpr auto pack=^^Pack;
using Pair = typename [:pack:]<int, double>;
static_assert(std::meta::is_same_type(^^Pair,^^Pack<int,double>));
static_assert(std::meta::type_of(std::meta::reflect_constant(42))==^^int);
static_assert(std::meta::extract<int>(std::meta::reflect_constant(42)) == 42);
static_assert([:std::meta::reflect_constant(-2):] == -2);
int main(){typename [:b:] x{}; x.x[2]=1; return x.x[2]!=1;}
EOF

cat >advanced.cpp <<'EOF'
#include <meta>
#include <array>
#include <vector>
#include <string>
#include <tuple>
#include <concepts>
#include <type_traits>
template<class T, class U=T, int N = sizeof(U)> struct Trio {};
template<class T> using Always = int;
template<class T> requires std::integral<T> using ID=T;
template<std::integral T> struct Integral{};
template<auto V> struct Tag{};
template<auto... V> struct Tags{};
template<template<class...> class Q, class... T> struct Bind{};
template<class...> struct Pack{};
enum class Mode { open, closed };
template<Mode M> struct Flag{};
template<unsigned char X> struct Byte{};
template<class T> struct Poison { static_assert(sizeof(T) == 2); };
template<class T> struct Bad { using X = typename T::x; };
template<class T> using Ptr = T*;
template<typename T> using X = typename T::x;
template<class T> requires (sizeof(T) == 2) struct Narrow{};
template<class T, class U = typename T::x> struct Needs{};
struct Has {using x=double;};
consteval bool double_check(std::meta::info t) {
    auto b = std::meta::substitute(^^Trio, {t});
    return std::meta::template_arguments_of(b)[1] == t;
}
static_assert(double_check(^^long));
static_assert(std::meta::substitute(^^Trio,{^^double})==^^Trio<double,double,8>);
static_assert(std::meta::substitute(^^std::vector,{^^double})==^^std::vector<double>);
static_assert(std::meta::substitute(^^std::tuple,{^^double,^^int})==^^std::tuple<double,int>);
static_assert(std::meta::substitute(^^std::basic_string,{^^char})==^^std::basic_string<char>);
static_assert(std::meta::substitute(^^Always,{^^int})!=std::meta::substitute(^^Always,{^^long}));
static_assert(std::meta::substitute(^^Always,{^^int})==^^Always<int>);
static_assert(!std::meta::can_substitute(^^Ptr,{^^int&}));
static_assert(!std::meta::can_substitute(^^X,{^^int}));
static_assert(!std::meta::can_substitute(^^Needs,{^^int}));
static_assert(std::meta::can_substitute(^^Needs,{^^Has}));
static_assert(!std::meta::can_substitute(^^Narrow,{^^int}));
static_assert(std::meta::can_substitute(^^Poison,{^^int}));
static_assert(std::meta::can_substitute(^^Bad,{^^int}));
static_assert(!std::meta::can_substitute(^^ID,{^^double}));
static_assert(std::meta::can_substitute(^^ID,{^^int}));
static_assert(!std::meta::can_substitute(^^Integral,{^^double}));
static_assert(std::meta::can_substitute(^^Integral,{^^int}));
static_assert(!std::meta::can_substitute(^^Byte,{std::meta::reflect_constant(256)}));
static_assert(!std::meta::can_substitute(^^Byte,{std::meta::reflect_constant(-1)}));
static_assert(!std::meta::can_substitute(^^Byte,{std::meta::reflect_constant(3.0)}));
static_assert(std::meta::can_substitute(^^Byte,{std::meta::reflect_constant(255)}));
static_assert(!std::meta::can_substitute(^^Flag,{std::meta::reflect_constant(0)}));
static_assert(std::meta::can_substitute(^^Flag,{^^Mode::closed}));
static_assert(std::meta::substitute(^^Flag,{^^Mode::closed})==^^Flag<Mode::closed>);
static_assert(std::meta::substitute(^^Flag,{std::meta::reflect_constant(Mode::open)})==^^Flag<Mode::open>);
static_assert(std::meta::template_arguments_of(^^Tags<2,4u,7>)[1]==std::meta::reflect_constant(4u));
static_assert(std::meta::template_arguments_of(^^Bind<Pack,int>)[0]==^^Pack);
static_assert(std::meta::template_arguments_of(^^Tag<42>)[0]==std::meta::reflect_constant(42));
static_assert(std::meta::substitute(^^Tag,{std::meta::reflect_constant(2.5)})==^^Tag<2.5>);
static_assert(std::meta::extract<double>(std::meta::reflect_constant(2.5))==2.5);
static_assert(std::meta::extract<float>(std::meta::reflect_constant(2.5f))==2.5f);
static_assert(std::meta::reflect_constant(0.0)!=std::meta::reflect_constant(-0.0));
static_assert(std::meta::reflect_constant(1u)!=std::meta::reflect_constant(1));
static_assert(std::meta::extract<Mode>(std::meta::reflect_constant(Mode::open))==Mode::open);
static_assert(std::meta::extract<std::meta::info>(std::meta::reflect_constant(^^double))==^^double);
static_assert(std::meta::reflect_constant(nullptr)==std::meta::reflect_constant(nullptr));
static_assert(std::meta::can_substitute(^^Bind,{^^Pack,^^char}));
static_assert(!std::meta::can_substitute(^^Bind,{^^Flag,^^char}));
static_assert(!std::meta::can_substitute(^^Trio,{^^Pack}));
static_assert(std::meta::template_arguments_of(^^Trio<int>)[2]==std::meta::reflect_constant(4));
static_assert(std::meta::template_arguments_of(^^Always<short>)[0]==^^short);
static_assert(std::meta::template_arguments_of(^^Tag<2.5>)[0] == std::meta::reflect_constant(2.5));
consteval std::meta::info encode(double n) { return std::meta::reflect_constant(n); }
consteval double decode(std::meta::info i) { return std::meta::extract<double>(i); }
static_assert(decode(encode(-3.25)) == -3.25);
static_assert(!std::meta::has_identifier(^^Always<int>));
static_assert(std::meta::template_of(^^Always<int>) == ^^Always);
static_assert(std::meta::is_type_alias(^^Always<int>));
static_assert(std::meta::is_alias_template(^^Always));
int main() {}
EOF

cat >bad.txt <<'EOF'
can_substitute(^^int,{^^int})
can_substitute(^^S,{^^P::x})
substitute(^^S,{})
substitute(^^S,{^^int,^^long})
substitute(^^S,{std::meta::reflect_constant(1)})
substitute(^^OnlyWide,{^^char})
substitute(^^Inner,{^^int})
substitute(^^Byte,{std::meta::reflect_constant(300)})
substitute(^^S,{3})
reflect_constant("abc")
extract<int>(std::meta::reflect_constant(1.25))
EOF

for compiler in "$c" ${REFLECTION_CXX:+"$REFLECTION_CXX"}; do
    for source in sub advanced; do
        "$compiler" -std=c++26 -freflection -Werror -O3 "$source.cpp" -o run
        ./run
    done
    while read -r query; do
        cat >bad.cpp <<EOF
#include <meta>
struct P { int x; };
template<class T> struct S {};
template<class T> requires (sizeof(T)>1) struct OnlyWide {};
template<class T> using Inner = typename T::type;
template<unsigned char N> struct Byte {};
constexpr auto bad = std::meta::$query;
EOF
        if "$compiler" -std=c++26 -freflection -fsyntax-only bad.cpp >err 2>&1; then
            echo "accepted invalid query $query" >&2
            exit 1
        fi
        grep -q 'error:' err || { cat err >&2; exit 1; }
    done <bad.txt
done
echo 'reflection substitution tests passed'
