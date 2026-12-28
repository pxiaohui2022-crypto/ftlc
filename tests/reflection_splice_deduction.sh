#!/bin/sh
set -eu
c=$(realpath "$(command -v "$1")")
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
cd "$d"
cat >types.hpp <<'EOF'
#include <meta>
using namespace std::meta;
template<class T> struct Field { T data; };
template<class T, class U> struct Entry {
    U data;
    constexpr Entry(U v) : data(v) {}
};
template<class T> using Value = Entry<void, T>;
template<class T> using Nested = typename T::type;
struct Label { using type = double; };
EOF
cat >main.cpp <<'EOF'
#include "types.hpp"
constexpr Value ordinary{11};
constexpr [:^^Value:] item{5};
constexpr typename [:^^Field:] field{3.5};
static_assert(ordinary.data == 11 && item.data == 5 && field.data == 3.5);
static_assert(is_same_type(^^decltype(item), ^^const Entry<void, int>));
template<info R> constexpr int sum() {
    typename [:R:] first{3};
    typename [:R:] second(7);
    return first.data + second.data;
}
static_assert(sum<^^Field>() == 10 && sum<^^Value>() == 10);
template<class T> using Select = [: is_scalar_type(^^T) ? ^^T : substitute(^^Nested, {^^T}) :];
template<class T> using Copy = [: [] {
    std::vector<info> order;
    order.push_back(^^T);
    return order[0];
}() :];
static_assert(is_same_type(^^Select<int>, ^^int));
static_assert(is_same_type(^^Select<Label>, ^^double));
static_assert(is_same_type(^^Copy<char>, ^^char));
int main() {
    Select<int> x = 6;
    Copy<long> y = 4;
    return x + y != sum<^^Value>();
}
EOF
cat >invalid.txt <<'EOF'
typename [:^^Field:]* p = nullptr;
typename [:^^Field:] values[2]{};
void f(typename [:^^Field:] x);
using A = [:^^Field:];
typename [:^^Value:] x;
int main() { [:^^Field:] x{1}; return x.data; }
using Bad = [: false ? ^^int : substitute(^^Nested, {^^int}) :];
int main(int n, char**) { auto f = [](int i) { info v = ^^int; return i; }; return f(n); }
EOF
for compiler in "$c" ${REFLECTION_CXX:+"$REFLECTION_CXX"}; do
    for opt in -O0 -O3; do
        "$compiler" -std=c++26 -freflection "$opt" -Werror main.cpp -o app
        ./app
        if [ "$compiler" = "$c" ]; then
            "$compiler" --native-link -std=c++26 -freflection "$opt" -Werror main.cpp -o native
            ./native
        fi
    done
    while IFS= read -r code; do
        printf '%s\n' '#include "types.hpp"' "$code" >bad.cpp
        if "$compiler" -std=c++26 -freflection -fsyntax-only bad.cpp >err 2>&1; then
            echo "accepted invalid class deduction or reflection in $code" >&2
            exit 1
        fi
        grep -q 'bad.cpp:2:.*error:' err && ! grep -q 'internal compiler error' err || { cat err >&2; exit 1; }
    done <invalid.txt
done
echo 'C++26 splice deduction and immediate contexts tests passed'
