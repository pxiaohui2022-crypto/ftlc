#!/bin/sh
# Member descriptions snapshot annotation values at the point of evaluation.
set -eu
c=$(realpath "$(command -v "$1")")
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
cd "$d"
cat >values.cpp <<'EOF'
#include <meta>
using namespace std::meta;
struct Cell;
struct Pair { int x, y; };
struct Trace { int& n; constexpr ~Trace() { ++n; } };
constexpr int scale = 5;
constexpr int axis[] = {2, 3};
enum class Mark { node };
[[=13]] int source;

consteval int invalid(data_member_options opts) {
    int n = 0;
    try {
        Trace tr{n};
        data_member_spec(^^int, opts);
    } catch (std::meta::exception& e) {
        return n == 1 && e.from() == ^^std::meta::data_member_spec ? 1 : 2;
    }
    return 0;
}
static_assert(invalid({.name="x"}) == 0);
static_assert(invalid({.name=""}) == 1 && invalid({.name="a.b"}) == 1);
static_assert(invalid({.name="", .annotations={reflect_object(source)}}) == 1);
static_assert(invalid({.name="x", .alignment=3}) == 1);
static_assert(invalid({.name="x", .bit_width=-1}) == 1);
static_assert(invalid({.name="x", .annotations={^^int}}) == 1);
static_assert(invalid({.name="x", .annotations={reflect_object(axis)}}) == 1);
consteval info make(data_member_options o) { return data_member_spec(^^int, o); }
static_assert(make({.name="i", .annotations={reflect_object(scale)}}) ==
              make({.name="i", .annotations={reflect_constant(5)}}));
consteval {
    int v = 1;
    data_member_options o{.name="bad name", .alignment=3, .annotations={^^int}};
    o.name = "id";
    o.alignment = 8;
    o.annotations = {^^v, ^^Mark::node, annotations_of(^^source)[0], reflect_constant(Pair{4,9})};
    if (invalid(o) != 1) throw 2;
    info first = data_member_spec(^^int, o);
    v = 8;
    info second = data_member_spec(^^int, o);
    if (first == second) throw 1;
    v = 11;
    define_aggregate(^^Cell, {second});
}
static_assert(alignof(Cell) == 8 && Cell{15}.id == 15);
static_assert(annotations_of(^^Cell::id).size() == 4);
static_assert(extract<int>(annotations_of(^^Cell::id)[0]) == 8);
static_assert(extract<Mark>(annotations_of(^^Cell::id)[1]) == Mark::node);
static_assert(extract<int>(annotations_of(^^Cell::id)[2]) == 13);
static_assert([:constant_of(annotations_of(^^Cell::id)[3]):].y == 9);
int main() { Cell c{3}; return c.id != 3; }
EOF
cat >bad.txt <<'EOF'
int x = 1;
constexpr int x[] = {1};
struct Hidden { private: int a = 1; }; constexpr Hidden x;
int x();
EOF
for compiler in "$c" ${REFLECTION_CXX:+"$REFLECTION_CXX"}; do
    for opt in -O0 -O3; do
        "$compiler" -std=c++26 -freflection -Werror "$opt" values.cpp -o values
        ./values
        if [ "$compiler" = "$c" ]; then
            "$compiler" --native-link -std=c++26 -freflection -Werror "$opt" values.cpp -o native
            ./native
        fi
    done
    while IFS= read -r declaration; do
        cat >bad.cpp <<EOF
#include <meta>
using namespace std::meta;
$declaration
constexpr auto field = data_member_spec(^^int, {.name="i", .annotations={^^x}});
EOF
        if "$compiler" -std=c++26 -freflection -fsyntax-only bad.cpp >err 2>&1; then
            echo "accepted invalid annotation in $declaration" >&2
            exit 1
        fi
        grep -q 'error:' err && ! grep -q 'internal compiler error' err || { cat err >&2; exit 1; }
    done <bad.txt
done
echo 'C++26 member description values tests passed'
