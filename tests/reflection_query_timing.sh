#!/bin/sh
# Reflections in a consteval function can observe intervening definitions.
set -eu
c=$(realpath "$(command -v "$1")")
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
cd "$d"
cat >table.cpp <<'EOF'
#include <meta>
using namespace std::meta;
template<int> struct Column;
consteval int first_free() {
    int n = 0;
    while (is_complete_type(substitute(^^Column, {reflect_constant(n)}))) ++n;
    return n;
}
consteval info append(info type) {
    return define_aggregate(substitute(^^Column, {reflect_constant(first_free())}),
                            {data_member_spec(type, {.name="value"})});
}
consteval info pending() {
    info args[1];
    args[0] = reflect_constant(first_free());
    return substitute(^^Column, args);
}
consteval int state() {
    return extract<int>(reflect_constant(is_complete_type(^^Column<1>) ? 7 : 4));
}
static_assert((pending() == ^^Column<0>) && first_free() == 0);
consteval { if (append(^^long) != ^^Column<0>) throw 1; }
static_assert((pending() == ^^Column<1>) && state() == 4);
consteval { if (append(^^double) != ^^Column<1>) throw 2; }
static_assert((pending() == ^^Column<2>) && state() == 7);
consteval { if (append(^^char) != ^^Column<2>) throw 3; }
static_assert(first_free() == 3);
static_assert(type_of(^^Column<0>::value) == ^^long);
static_assert(type_of(^^Column<1>::value) == ^^double);
int main() {
    Column<0> a{3};
    Column<1> b{0.5};
    Column<2> c{2};
    return a.value + b.value + c.value != 5.5;
}
EOF
cat >fixed.cpp <<'EOF'
#include <meta>
using namespace std::meta;
template<int> struct Fixed;
consteval void generate() {
    constexpr int k = is_complete_type(^^Fixed<0>) ? 1 : 0;
    define_aggregate(substitute(^^Fixed, {reflect_constant(k)}), {});
}
consteval { generate(); }
consteval { generate(); }
EOF
for compiler in "$c" ${REFLECTION_CXX:+"$REFLECTION_CXX"}; do
    for opt in -O0 -O3; do
        "$compiler" -std=c++26 -freflection -Werror "$opt" table.cpp -o table
        ./table
        if [ "$compiler" = "$c" ]; then
            "$compiler" --native-link -std=c++26 -freflection -Werror "$opt" table.cpp -o native
            ./native
        fi
    done
    if "$compiler" -std=c++26 -freflection -fsyntax-only fixed.cpp >err 2>&1; then
        echo "accepted duplicate definition using a fixed constexpr index" >&2
        exit 1
    fi
    grep -q 'error:.*complete' err && ! grep -q 'internal compiler error' err || { cat err >&2; exit 1; }
done
echo 'C++26 reflection query timing tests passed'
