#!/bin/sh
set -eu
ulimit -c 0
c=$(realpath "$(command -v "$1")")
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
cd "$d"
cat >seq.hpp <<'EOF'
#include <utility>
#include <tuple>
#include <type_traits>
using Seq = std::integer_sequence<int, 4, -1, 2>;
constexpr Seq values{};
EOF
cat >main.cpp <<'EOF'
#include "seq.hpp"
static_assert(std::tuple_size_v<Seq> == 3);
static_assert(std::tuple_size_v<const Seq> == 3);
static_assert(std::is_same_v<std::tuple_element_t<1, const Seq>, int>);
static_assert(std::is_same_v<decltype(std::get<2>(values)), int>);
static_assert(noexcept(std::get<0>(values)) && std::get<1>(values) == -1);
constexpr auto [first, middle, last] = values;
static_assert(first == 4 && middle == -1 && last == 2);
constexpr int digits() {
    int result = 0;
    template for (constexpr auto v : values) result = 10*result + v;
    return result;
}
template<unsigned N> constexpr int indices() {
    static constexpr auto ids = std::make_index_sequence<N>{};
    int result = 0;
    template for (constexpr auto index : ids) {
        static_assert(index < N);
        result = 10*result + index;
    }
    return result;
}
static_assert(digits() == 392 && indices<0>() == 0 && indices<4>() == 123);
int main() {
    constexpr auto [a, b, c] = Seq{};
    static_assert(a == 4 && b == -1 && c == 2);
    auto [x, y, z] = values;
    ++y;
    if (x != first || y || z != last || std::get<1>(values) != middle) return 1;
    int result = 0;
    template for (auto v : Seq{}) result = 10*result + v;
    template for (auto v : std::index_sequence<>{}) result = 1;
    return result != 392;
}
EOF
cat >invalid.txt <<'EOF'
constexpr auto bad = std::get<3>(values);
using Bad = std::tuple_element_t<3, Seq>;
auto [a, b] = values;
void f() { auto [a, b, c, d] = Seq{}; }
static_assert(std::get<0>(values) == 8);
static_assert(std::tuple_size_v<Seq> == 0);
auto [a, b, c] = values; static_assert(a == 4);
void f() { template for (constexpr auto item : Seq{}) (void)item; }
EOF
for compiler in "$c" ${REFLECTION_CXX:+"$REFLECTION_CXX"}; do
    for opt in -O0 -O3; do
        "$compiler" -std=c++26 "$opt" -Werror main.cpp -o app
        ./app
        if [ "$compiler" = "$c" ]; then
            "$compiler" --native-link -std=c++26 "$opt" -Werror main.cpp -o native
            ./native
        fi
    done
    while IFS= read -r code; do
        printf '%s\n' '#include "seq.hpp"' "$code" >bad.cpp
        if "$compiler" -std=c++26 -fsyntax-only bad.cpp >err 2>&1; then
            echo "accepted invalid integer sequence binding in $code" >&2
            exit 1
        fi
        grep -q 'error:' err && ! grep -q 'internal compiler error' err || { cat err >&2; exit 1; }
    done <invalid.txt
    printf '%s\n' '#include "seq.hpp"' 'constexpr int bad = std::get<1>(values);' >bad.cpp
    if "$compiler" -std=c++23 -fsyntax-only bad.cpp >err 2>&1; then
        echo 'exposed integer sequence get before C++26' >&2
        exit 1
    fi
    grep -q 'bad.cpp:2:.*error:' err || { cat err >&2; exit 1; }
done
echo 'C++26 integer sequence expansion tests passed'
