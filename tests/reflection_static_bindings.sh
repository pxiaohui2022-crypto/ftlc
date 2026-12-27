#!/bin/sh
# Static array decomposition, reflection initialization and concept substitution.
set -eu
ulimit -c 0
c=$(realpath "$1")
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
cd "$d"
cat >test.cpp <<'EOF'
#include <meta>
#include <type_traits>
using namespace std::meta;
using M = decltype(^^int);
constexpr M empty;
static_assert(empty == M{} && empty == M() && !is_type(empty));
static_assert(std::meta::info{^^int} == std::meta::info(^^int));
consteval bool check_null() {
    M value;
    return value == empty;
}
static_assert(check_null());

template<class T> concept HasSize = requires(T x) { x.size; };
struct Record { int size; };
static_assert(is_concept(^^HasSize));
static_assert(can_substitute(^^HasSize, {^^int}));
static_assert(!can_substitute(^^HasSize, {}) && !can_substitute(^^HasSize, {^^int,^^char}));
static_assert(!can_substitute(^^HasSize, {reflect_constant(3)}));
static_assert(substitute(^^HasSize, {^^int}) == reflect_constant(false));
static_assert([:substitute(^^HasSize, {^^Record}):]);
template<class... Ts> concept Binary = sizeof...(Ts) == 2;
static_assert(extract<bool>(substitute(^^Binary,{^^int,^^double})));
static_assert(!extract<bool>(substitute(^^Binary,{})));
template<int I> concept Odd = I%2 == 1;
static_assert(extract<bool>(substitute(^^Odd,{reflect_constant(7)})));
namespace positive { template<class T> concept Valid = true; }
namespace negative { template<class T> concept Valid = false; }
static_assert(substitute(^^positive::Valid,{^^int}) != substitute(^^negative::Valid,{^^int}));

int data[] = {3, 4};
namespace storage { auto [first, second] = data; }
constexpr auto ctx = access_context::current();
static_assert(members_of(^^storage, ctx).size() == 1);
static_assert(!has_identifier(members_of(^^storage, ctx)[0]));
static_assert(type_of(members_of(^^storage, ctx)[0]) == ^^int[2]);
static_assert(is_structured_binding(^^storage::first) && !is_variable(^^storage::first));
static_assert(identifier_of(^^storage::second) == "second");
auto& [left, right] = data;
auto pointer = data;
static_assert(std::is_same_v<decltype(pointer), int*>);
constexpr int source[] = {5, 6};
constexpr auto [five, six] = source;
static_assert(five == 5 && six == 6);
int matrix[][2] = {{1,2}, {3,4}};
auto [row0, row1] = matrix;
static_assert(std::is_same_v<decltype(row0), int[2]>);
int calls;
auto& read_array() { ++calls; return data; }
auto [a, b](read_array());
int counter() {
    static auto [x, y] = data;
    return ++x + y;
}
int copies;
struct Tracked {
    int value;
    Tracked(int n) : value(n) {}
    Tracked(const Tracked& x) : value(x.value) { ++copies; }
    ~Tracked() { --copies; }
};
Tracked items[] = {2, 5};
auto [x, y]{items};
int main() {
    if (calls != 1 || a != 3 || b != 4 || counter() != 8) return 1;
    [:^^storage::first:] += 2;
    right += 3;
    if (storage::first != 5 || storage::second != 4 || left != 3 || data[1] != 7) return 2;
    if (&left != data || &storage::first == data || counter() != 9) return 3;
    ++row0[1];
    if (matrix[0][1] != 2 || row0[1] != 3 || row1[0] != 3) return 4;
    ++x.value;
    return copies != 2 || items[0].value != 2 || x.value != 3 || y.value != 5;
}
EOF
cat >bad.txt <<'EOF'
using M = decltype(^^int); constexpr auto bad = M{1};
using M = decltype(^^int); constexpr M bad{0};
constexpr std::meta::info empty; constexpr auto bad = [:empty:];
template<class T> concept Good = true; constexpr auto bad = std::meta::substitute(^^Good,{});
int a[] = {2,3}; auto [x] = a;
struct A { A(){} A(const A&) = delete; }; A a[2]; auto [x,y] = a;
int a[] = {2,3}; const auto [x,y] = a; void f() { ++x; }
EOF
for compiler in "$c" ${REFLECTION_CXX:+"$REFLECTION_CXX"}; do
    for opt in -O0 -O3; do
        "$compiler" -std=c++26 -freflection "$opt" -Werror test.cpp -o test
        ./test
        if [ "$compiler" = "$c" ]; then
            "$compiler" --native-link -std=c++26 -freflection "$opt" -Werror test.cpp -o native
            ./native
        fi
    done
    while IFS= read -r source; do
        printf '%s\n' '#include <meta>' "$source" >bad.cpp
        if "$compiler" -std=c++26 -freflection -fsyntax-only bad.cpp >err 2>&1; then
            echo "unexpected acceptance by $compiler: $source" >&2
            exit 1
        fi
        grep -q 'error:' err || { cat err >&2; exit 1; }
    done <bad.txt
done
echo 'C++26 reflected static binding and substitution tests passed'
