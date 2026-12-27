#!/bin/sh
set -eu
c=$(realpath "$1")
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
cd "$d"

cat >traits.cpp <<'EOF'
#include <meta>
#include <tuple>
#include <variant>
#include <array>
struct A { int n; }; struct B : A {};
struct P{virtual ~P(){}};
enum class Small : unsigned short {a};
using Alias = const int;
using Fn = int(double);
using Ar = const int[2][3];
consteval bool check(std::meta::info t,std::meta::info u) {
 return std::meta::is_const_type(t) && std::meta::remove_cv(t)==u && std::meta::is_same_type(t,^^const int);
}
static_assert(check(^^Alias,^^int));
static_assert(std::meta::is_class_type(^^A));
static_assert(std::meta::is_integral_type(^^const int));
static_assert(std::meta::is_enum_type(^^Small));
static_assert(std::meta::is_pointer_type(^^int*));
static_assert(std::meta::is_signed_type(^^int));
static_assert(std::meta::is_base_of_type(^^A,^^B));
static_assert(std::meta::is_convertible_type(^^B*,^^A*));
static_assert(std::meta::is_reflection_type(^^std::meta::info));
static_assert(std::meta::has_virtual_destructor(^^P));
static_assert(std::meta::is_swappable_type(^^int));
static_assert(std::meta::is_nothrow_convertible_type(^^int,^^double));
static_assert(std::meta::is_constructible_type(^^int,{^^double}));
static_assert(std::meta::is_invocable_type(^^Fn,{^^double}));
static_assert(std::meta::add_const(^^int)==^^const int);
static_assert(std::meta::remove_pointer(^^const int*)==^^const int);
static_assert(std::meta::remove_reference(^^const int&)==^^const int);
static_assert(std::meta::add_lvalue_reference(^^int)==^^int&);
static_assert(std::meta::make_unsigned(^^int)==^^unsigned);
static_assert(std::meta::underlying_type(^^Small)==^^unsigned short);
static_assert(std::meta::remove_all_extents(^^Ar)==^^const int);
static_assert(std::meta::rank(^^Ar)==2 && std::meta::extent(^^Ar,1)==3 && std::meta::extent(^^Ar)==2);
static_assert(std::meta::common_type({^^double,^^int})==^^double);
static_assert(std::meta::common_reference({^^int&,^^const int&})==^^const int&);
static_assert(std::meta::invoke_result(^^Fn,{^^double})==^^int);
static_assert(std::meta::tuple_size(^^std::tuple<char,int>)==2);
static_assert(std::meta::tuple_element(1,^^std::tuple<char,int>)==^^int);
static_assert(std::meta::variant_size(^^std::variant<double,char>)==2);
static_assert(std::meta::variant_alternative(1,^^std::variant<double,char>)==^^char);
static_assert(std::meta::is_layout_compatible_type(^^A,^^B));
static_assert(!std::meta::is_invocable_type(^^int,{^^double}));
static_assert(std::meta::is_invocable_r_type(^^long,^^Fn,{^^int}));
static_assert(std::meta::tuple_size(^^std::array<double, 5>) == 5);
static_assert(std::meta::is_fundamental_type(^^std::meta::info));
static_assert(!std::meta::is_enum_type(^^std::meta::info));
static_assert(!std::meta::is_compound_type(^^std::meta::info));
static_assert(!std::meta::is_integral_type(^^std::meta::info));
int main() {
    typename [:std::meta::make_unsigned(^^int):] i = 1;
    return check(^^Alias,^^int) && i - 2 > 0 ? 0 : 1;
}
EOF

cat >bad.txt <<'EOF'
is_class_type(^^P::x)
make_unsigned(^^bool)
underlying_type(^^int)
common_type({})
tuple_element(1,^^std::array<int,1>)
variant_alternative(1,^^std::variant<double>)
extent(^^int,^^int)
is_same_type(^^int)
is_same_type(^^int,0)
remove_cv(^^P::x)
invoke_result(^^int,{^^double})
EOF

for compiler in "$c" ${REFLECTION_CXX:+"$REFLECTION_CXX"}; do
    for opt in -O0 -O3; do
        "$compiler" -std=c++26 -freflection "$opt" -Werror traits.cpp -o run
        ./run
    done
    while read -r query; do
        cat >bad.cpp <<EOF
#include <meta>
#include <array>
#include <variant>
struct P { int x; };
constexpr auto bad = std::meta::$query;
EOF
        if "$compiler" -std=c++26 -freflection -fsyntax-only bad.cpp >err 2>&1; then
            echo "accepted invalid query $query" >&2
            exit 1
        fi
        grep -q 'error:' err || { cat err >&2; exit 1; }
    done <bad.txt
done
echo 'reflection type trait tests passed'
