#!/bin/sh
set -eu
c=$(realpath "$(command -v "$1")")
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
cd "$d"
cat >ok.cpp <<'EOF'
#include <tuple>
#include <type_traits>
namespace custom {
struct Point { int x, y; };
template<unsigned long I> constexpr int& get(Point& p) {
    if constexpr (I == 0) return p.y;
    else return p.x;
}
template<unsigned long I> constexpr const int& get(const Point& p) {
    if constexpr (I == 0) return p.y;
    else return p.x;
}
struct Tag {
    template<int> constexpr int get() & { return 1; }
    template<int> constexpr int get() && { return 2; }
    template<int> constexpr int get() const & { return 3; }
};
struct Buffer {
    int data[3];
    friend constexpr const int* begin(const Buffer& b) { return b.data; }
    friend constexpr const int* end(const Buffer& b) { return b.data+3; }
};
}
template<> struct std::tuple_size<custom::Point> : std::integral_constant<int, 2> {};
template<unsigned long I> struct std::tuple_element<I, custom::Point> { using type = int; };
template<> struct std::tuple_size<custom::Tag> : std::integral_constant<int, 1> {};
template<> struct std::tuple_element<0, custom::Tag> { using type = int; };

int begins, ends, reads;
struct Iter {
    int value;
    constexpr Iter& operator++() { ++value; return *this; }
    constexpr bool operator!=(Iter rhs) const { return value != rhs.value; }
    constexpr int operator-(Iter rhs) const { return value-rhs.value; }
    constexpr Iter operator+(int n) const { return {value+n}; }
    constexpr int operator*() const {
        if (!std::is_constant_evaluated()) ++reads;
        return 2*value;
    }
};
struct Range {
    constexpr Iter begin() const { if (!std::is_constant_evaluated()) ++begins; return {1}; }
    constexpr Iter end() const { if (!std::is_constant_evaluated()) ++ends; return {4}; }
};
constexpr custom::Point point{1, 2};
constexpr custom::Tag tag{};
constexpr custom::Buffer buffer{{4, 5, 6}};
constexpr Range range{};
int main() {
    int n = 0;
    template for (constexpr auto i : point) n = 10*n+i;
    custom::Point p{5, 7};
    template for (auto& i : p) { ++i; n = 10*n+i; }
    if (p.x != 6 || p.y != 8 || n != 2186) return 1;
    custom::Tag t{};
    n = 0;
    template for (auto i : t) n = 10*n+i;
    template for (auto i : custom::Tag{}) n = 10*n+i;
    template for (constexpr auto i : tag) n = 10*n+i;
    template for (constexpr auto i : buffer) n = 10*n+i;
    if (n != 123456) return 2;
    n = 0;
    template for (constexpr auto i : custom::Buffer{{7, 8, 9}}) n = 10*n+i;
    if (n != 789) return 4;
    n = 0;
    template for (constexpr auto i : range) { static_assert(i > 0); n = 10*n+i; }
    if (n != 246 || begins || ends || reads) return 3;
    n = 0;
    template for (auto i : range) { n += i; if (i == 4) break; }
    return n != 6 || begins != 1 || ends != 0 || reads != 2;
}
EOF
for compiler in "$c" ${REFLECTION_CXX:+"$REFLECTION_CXX"}; do
    for opt in -O0 -O3; do
        "$compiler" -std=c++26 "$opt" -Werror ok.cpp -o run
        ./run
        if [ "$compiler" = "$c" ]; then
            "$compiler" --native-link -std=c++26 "$opt" -Werror ok.cpp -o native
            ./native
        fi
    done
done
reject() {
    printf '%s\n' '#include <tuple>' "$1" 'int main() { template for (auto i : r) { (void)i; } }' >bad.cpp
    for compiler in "$c" ${REFLECTION_CXX:+"$REFLECTION_CXX"}; do
        if "$compiler" -std=c++26 -fsyntax-only bad.cpp >err 2>&1; then
            echo "unexpected acceptance by $compiler: $1" >&2
            exit 1
        fi
        grep -q 'error:' err || { cat err >&2; exit 1; }
    done
}
reject 'struct R { template<int> int get() { return 7; } } r;
template<> struct std::tuple_size<R> : std::integral_constant<int, 1> {};'
reject 'struct R {} r;
template<> struct std::tuple_size<R> : std::integral_constant<int, 1> {};
template<> struct std::tuple_element<0, R> { using type = int; };'
reject 'struct R { int* begin(); int* end(); } r;'
reject 'struct R { int n; int a[2]; constexpr int* begin(){return a;} constexpr int* end(){return a+n;} } r;'
reject 'struct It { int operator*(); bool operator!=(It); It& operator++(); };
struct R { It begin(); It end(); } r;'
echo 'custom tuple and iterator expansion tests passed'
