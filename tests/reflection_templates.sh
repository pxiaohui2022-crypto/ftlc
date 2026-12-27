#!/bin/sh
set -eu
c=$(realpath "$1")
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
cd "$d"

cat >templates.cpp <<'EOF'
#include <string>
#include <string_view>
#include <meta>
#include <array>
template<typename T, int N> struct Block { T values[N]; };
template<typename T, int N> struct Other {};
using A = Block<double,3>;
constexpr std::meta::info test = ^^Block<double, 3>;
static_assert(std::meta::has_template_arguments(test));
static_assert(!std::meta::has_template_arguments(^^A));
static_assert(!std::meta::has_template_arguments(^^int));
static_assert(std::meta::template_of(test) == ^^Block);
static_assert(std::meta::template_of(test) != ^^Other);
static_assert(std::meta::template_of(test) == std::meta::template_of(^^Block<int, 4>));
static_assert(std::meta::identifier_of(std::meta::template_of(test)) == "Block");
constexpr auto args = std::define_static_array(std::meta::template_arguments_of(test));
static_assert(args.size() == 2);
static_assert(args[0] == ^^double);
static_assert(std::meta::is_value(args[1]));
static_assert(std::meta::type_of(args[1]) == ^^int);
static_assert(std::meta::extract<int>(args[1]) == 3);
constexpr auto arr = std::define_static_array(std::meta::template_arguments_of(^^std::array<int, 4>));
static_assert(arr.size() == 2);
static_assert(std::meta::type_of(arr[1]) == ^^unsigned long);
static_assert(std::meta::extract<unsigned long>(arr[1]) == 4);
template<class... T> struct Pack {};
constexpr auto many = std::define_static_array(std::meta::template_arguments_of(^^Pack<char, double, int>));
static_assert(many.size() == 3);
static_assert(many[2] == ^^int);
static_assert(!std::meta::has_identifier(test));
template<class T> consteval bool view_args() {
    constexpr auto args = std::define_static_array(std::meta::template_arguments_of(^^T));
    return args.size() == 2 && args[0] == (^^char) && args[1] == (^^std::char_traits<char>)
        && std::meta::template_of(^^T) == ^^std::basic_string_view;
}
static_assert(view_args<std::string_view>());
static_assert(std::meta::is_type_alias(^^std::string_view));
static_assert(std::meta::is_type_alias(^^std::string));
static_assert(!std::meta::has_template_arguments(^^std::string_view));
static_assert(std::meta::parent_of(^^std::string_view) == ^^std);
static_assert(std::meta::identifier_of(^^std::string_view) == "string_view");
static_assert(std::meta::template_of(std::meta::dealias(^^std::string)) == ^^std::basic_string);
int main() { return std::meta::extract<int>(args[1]) != 3; }
EOF

cat >extract.cpp <<'EOF'
#include <meta>
template <int I> struct S {};
constexpr auto arg = std::meta::template_arguments_of(^^S<42>)[0];
constexpr auto bad = std::meta::extract<long>(arg);
EOF
cat >scalar.cpp <<'EOF'
#include <meta>
constexpr auto bad = std::meta::template_arguments_of(^^int).size();
EOF
cat >identifier.cpp <<'EOF'
#include <meta>
template <class T> struct S {};
constexpr auto bad = std::meta::identifier_of(^^S<int>);
EOF

for compiler in "$c" ${REFLECTION_CXX:+"$REFLECTION_CXX"}; do
    "$compiler" -std=c++26 -freflection -O3 -Werror templates.cpp -o run
    ./run
    for bad in extract scalar identifier; do
        if "$compiler" -std=c++26 -freflection -fsyntax-only "$bad.cpp" >err 2>&1; then
            echo "accepted invalid reflection in $bad.cpp" >&2
            exit 1
        fi
        grep -q 'error:' err || { cat err >&2; exit 1; }
    done
done
echo 'template reflection tests passed'
