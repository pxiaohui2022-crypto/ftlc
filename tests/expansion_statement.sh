#!/bin/sh
set -eu
c=$(realpath "$(command -v "$1")")
tests=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
cd "$d"
export LC_ALL=C
cp "$tests/list_expansion.cpp" list.cpp
cat > ranges.cpp <<'EOF'
#include <array>
#include <initializer_list>
#include <tuple>
#include <type_traits>
#include <utility>

constexpr int digits[] = {4, 8, 7};
constexpr std::array<int, 3> fixed{1, 4, 5};
constexpr std::initializer_list<int> tail = {6, 2};
constexpr auto mixed = std::tuple{1, 2u, 3L};
template<int N> constexpr int digit() { return N; }
constexpr int fold() {
    int n = 0;
    template for (constexpr auto i : digits) n = n * 10 + digit<i>();
    template for (constexpr auto i : fixed) n = n * 10 + digit<i>();
    template for (constexpr auto i : tail) n = n * 10 + digit<i>();
    return n;
}
static_assert(fold() == 48714562);
constexpr int select() {
    int n = 0;
    template for (constexpr auto i : mixed) {
        if constexpr (std::is_same_v<decltype(i), const unsigned>) {
            static_assert(i == 2);
            n += 7;
        }
        n = n * 10 + i;
    }
    return n;
}
static_assert(select() == 823);
struct Guard {
    int& count;
    int value;
    ~Guard() { ++count; }
};
int calls;
std::array<int, 2> source() { ++calls; return {3, 7}; }
int main(int argc, char**) {
    if (fold() != 48714562 || select() != 823 || *tail.begin() != 6 || tail.size() != 2) return 1;
    int a[] = {argc, argc+1}, sum = 0;
    template for (auto& i : a) { ++i; sum += i; }
    if (a[0] != 2 || a[1] != 3 || sum != 5) return 2;
    template for (int k = 3; auto i : source()) sum += k*i;
    if (calls != 1 || sum != 35) return 3;
    template for (auto i : std::tuple{}) sum += i;
    template for (auto i : std::array<int, 0>{}) ++sum;
    template for (constexpr auto i : std::array<int, 2>{1, 2}) sum += digit<i>();
    if (sum != 38) return 4;
    int destroyed = 0;
    template for (const auto& g : {Guard{destroyed, 3}, Guard{destroyed, 7}}) {
        sum += g.value;
        break;
    }
    if (destroyed != 1 || sum != 41) return 5;
    auto pair = std::pair{3, 2L};
    template for (auto& i : pair) ++i;
    if (pair.first != 4 || pair.second != 3) return 6;
    auto pairs = std::tuple{pair, std::pair{2L, 3}};
    template for (auto [x, y] : pairs) sum += x*y;
    if (sum != 59) return 7;
    int rows[][2] = {{2,3}, {5,7}};
    template for (auto& [x, y] : rows) x += y;
    template for (auto [x, y] : rows) { x += y; sum += x; }
    return sum != 86 || rows[0][0] != 5 || rows[1][0] != 12;
}
EOF
for opt in -O0 -O3; do
    for src in list.cpp ranges.cpp; do
        "$c" -std=c++26 "$opt" "$src" -o run 2>err || { cat err >&2; exit 1; }
        if grep -q 'static assertion not checked' err; then cat err >&2; exit 1; fi
        ./run
    done
done
reject() {
    if "$c" -std="$1" -pedantic-errors -fsyntax-only "$2" 2>err; then
        echo "unexpected success in $1" >&2
        cat "$2" >&2
        exit 1
    fi
    grep -Eq "error: .*($3)" err || { cat err >&2; exit 1; }
}
bad_body() {
    cat > bad.cpp <<EOF
#include <initializer_list>
int main(int n, char**) {
    constexpr static int a[] = {1, 2};
    $1
}
EOF
    reject "${3:-c++26}" bad.cpp "$2"
}
bad_body 'template for (auto i : a) {}' 'template' c++23
bad_body 'template for (return 5; auto i : a) {}' 'expression'
bad_body 'template for (auto i : 1) {}' 'array|decompose'
bad_body 'template for (int& i : a) {}' 'discards qualifiers'
bad_body 'int b[] = {n, n+1}; template for (constexpr auto i : b) {}' 'constant expression'
bad_body 'template for (constexpr int i : {n, 2}) {}' 'constant expression'
bad_body 'template for (constexpr int i : {1, 2}) i = 0;' 'read-only|const'
bad_body 'template for (constexpr int i : a) static_assert(i != 2);' 'static assertion'
bad_body 'std::initializer_list<int> b = {n}; template for (auto i : b) {}' 'constant'
echo 'C++26 expansion statement tests passed'
