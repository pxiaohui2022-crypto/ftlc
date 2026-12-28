#!/bin/sh
set -eu
c=$(realpath "$1")
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
cd "$d"

cat >func.cpp <<'EOF'
#include <meta>
using namespace std::meta;
constexpr int offset(int x) { return x + 2; }
constexpr int other(int x) { return x - 3; }
const auto& alias = offset;
constexpr auto* fp = &offset;
static_assert(reflect_function(alias) == ^^offset);
static_assert(reflect_function(*fp) == ^^offset);
template<int(&F)(int)> consteval auto by_ref() { return reflect_function(F); }
static_assert(by_ref<offset>() == ^^offset);
static_assert(by_ref<other>() != ^^offset);
extern int (&external)(int);
consteval bool missing() {
    try { reflect_function(external); }
    catch (const exception&) { return true; }
    return false;
}
static_assert(missing());
consteval int run(int x) {
    auto r=reflect_constant([](int v){return v+1;});
    return extract<int(*)(int)>(r)(x);
}
static_assert(run(41)==42);
static_assert(extract<int>([] { static constexpr int v=42; return ^^v; }())==42);
struct A { int* p; };
constexpr auto member = extract<const int* const A::*>(^^A::p);
int main(int argc, char**) {
    int x = 7; A a{&x};
    return *(a.*member)!=7 || alias(argc)!=argc+2 || [:reflect_function(*fp):](argc)!=argc+2;
}
EOF
cat >invalid.txt <<'EOF'
constexpr auto r=extract<const int* A::*>(^^A::p);
constexpr auto r=extract<long* const A::*>(^^A::p);
constexpr auto r=reflect_function(external);
int (*mutable_fp)(int)=other; constexpr auto r=reflect_function(*mutable_fp);
constexpr auto r=reflect_function(fp);
EOF
check() {
    compiler=$1
    for opt in -O0 -O3; do
        "$compiler" -std=c++26 -freflection -Werror "$opt" func.cpp -o run
        ./run
    done
    while read -r query; do
        printf '%s\n' '#include "func.cpp"' "$query" >bad.cpp
        if "$compiler" -std=c++26 -freflection -fsyntax-only bad.cpp >out 2>&1; then
            echo "accepted invalid query $query" >&2
            exit 1
        fi
        grep -q 'error:' out
    done <invalid.txt
}
check "$c"
if [ -n "${REFLECTION_CXX:-}" ]; then check "$REFLECTION_CXX"; fi
