#!/bin/sh
set -eu
c=$(realpath "$(command -v "$1")")
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
cd "$d"

cat >identity.cpp <<'EOF'
#include <meta>
#include <string>
#include <vector>
constexpr auto s = std::meta::dealias(^^std::string);
static_assert(std::meta::is_type_alias(^^std::string));
static_assert(!std::meta::has_template_arguments(^^std::string));
static_assert(std::meta::identifier_of(^^std::string) == "string");
static_assert(std::meta::has_template_arguments(s));
static_assert(!std::meta::has_identifier(s));
static_assert(s == ^^std::basic_string<char>);
static_assert(std::meta::template_of(s) == ^^std::basic_string);
static_assert(std::meta::identifier_of(std::meta::template_of(s)) == "basic_string");
constexpr auto sa = std::define_static_array(std::meta::template_arguments_of(s));
static_assert(sa.size() == 3);
static_assert(sa[0] == ^^char);
static_assert(sa[1] == ^^std::char_traits<char>);
static_assert(sa[2] == ^^std::allocator<char>);
template<class T> consteval bool check_vector() {
    constexpr auto v = ^^std::vector<T>;
    constexpr auto parts = std::define_static_array(std::meta::template_arguments_of(v));
    return std::meta::has_template_arguments(v) && !std::meta::has_identifier(v)
        && std::meta::template_of(v) == (^^std::vector)
        && std::meta::identifier_of(std::meta::template_of(v)) == "vector"
        && parts.size() == 2 && parts[0] == (^^T) && parts[1] == (^^std::allocator<T>);
}
static_assert(check_vector<double>());
static_assert(check_vector<int>());
static_assert(check_vector<unsigned char>());
static_assert(std::meta::size_of(s) == sizeof(std::string));
static_assert(std::meta::alignment_of(^^std::vector<int>) == alignof(std::vector<int>));

namespace user {
template<class T> struct vector { T* begin; T* end; T* limit; };
}
constexpr auto other = ^^user::vector<int>;
static_assert(std::meta::template_of(other) != ^^std::vector);
static_assert(std::meta::template_arguments_of(other).size() == 1);
int main() { return !check_vector<float>(); }
EOF

check() {
    compiler=$1
    shift
    "$compiler" "$@" -std=c++26 -freflection -Werror -O3 identity.cpp -o run
    ./run
}
check "$c" --native-link -fnative-cxx
check "$c" --native-link -fnative-cxx -fgnu-vector-abi
check "$c" --native-link -fnative-cxx -fgnu-string-abi
check "$c" --native-link -fnative-cxx -fgnu-vector-abi -fgnu-string-abi
if [ -n "${REFLECTION_CXX:-}" ]; then check "$REFLECTION_CXX"; fi
echo 'native container reflection tests passed'
