#!/bin/sh
# Re-reflect an entity through a spliced scope and use it in a pack expansion.
set -eu
ulimit -c 0
c=$(realpath "$1")
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
cd "$d"
cat >defs.hpp <<'EOF'
#include <meta>
#include <tuple>
#include <type_traits>
#include <utility>
struct Row {
    int x;
    short y;
    using type = long;
    static constexpr int count = 2;
    static constexpr int next(int i) { return i+1; }
    struct Child { static constexpr int id = 3; };
};
enum class Mode { full, empty };
namespace api {
    using size_type = unsigned long;
    constexpr int id = 4;
    constexpr int read() { return id; }
    struct Item {};
}
namespace alias = api;
template<int N> struct Store { static constexpr int count = N; };
constexpr auto row = ^^Row;
EOF
cat >test.cpp <<'EOF'
#include "defs.hpp"
constexpr auto x = ^^[:row:]::x;
constexpr auto y = ^^[:row:]::y;
static_assert(x == ^^Row::x && y == ^^Row::y);
static_assert(^^[:row:]::next == ^^Row::next);
static_assert(^^[:row:]::Child::id == ^^Row::Child::id);
static_assert(^^[:row:]::type == ^^Row::type);
static_assert(^^[:row:]::type != ^^long);
static_assert(^^[:row:]::type&& == ^^long&&);
static_assert(^^[:row:]::type const == ^^long const);
static_assert(^^[:row:]::type volatile* == ^^long volatile*);
static_assert(^^[:row:]::type(*)(int) == ^^long(*)(int));
static_assert(^^[:^^Mode:]::full == ^^Mode::full);
static_assert(^^[:^^api:]::id == ^^api::id);
static_assert(^^[:^^api:]::read == ^^api::read);
static_assert(^^[:^^alias:]::Item == ^^api::Item);
static_assert(^^[:^^alias:]::size_type == ^^api::size_type);
static_assert(^^template [:^^Store:]<7>::count == ^^Store<7>::count);
template<std::meta::info... M>
using types = std::tuple<typename [:std::meta::type_of(M):]...>;
static_assert(std::is_same_v<types<x,y>, std::tuple<int,short>>);
template<class... T> constexpr int total() {
    int n = 0;
    template for (constexpr auto i : {0,1}) {
        constexpr auto m = ^^[:^^T...[i]:]::count;
        n += [:m:];
    }
    return n;
}
static_assert(total<Row,Store<7>>() == 9);
template<std::meta::info... M> int encode(const Row& r) {
    int n = 0;
    template for (constexpr auto i : {0,1}) { n = 10*n + r.[:M...[i]:]; }
    return n;
}
template<class T, unsigned long... I>
constexpr auto tie_fields(T& t, std::index_sequence<I...>) {
    constexpr auto m = std::define_static_array(
        std::meta::nonstatic_data_members_of(^^T, std::meta::access_context::unchecked()));
    return std::tie(t.[:m[I]:]...);
}
int main() {
    Row r{3,4};
    auto refs = tie_fields(r, std::make_index_sequence<2>{});
    std::get<1>(refs) = 9;
    if (r.y != 9 || encode<x,y>(r) != 39) return 1;
    return encode<y,x>(r) != 93;
}
EOF
cat >bad.txt <<'EOF'
constexpr auto m = ^^[:row:];
constexpr auto m = ^^[:^^Row::next:];
class Hidden { int v; }; constexpr auto m = ^^[:^^Hidden:]::v;
constexpr auto m = ^^[:^^api:]::Row;
constexpr auto m = ^^[:^^int:]::x;
constexpr auto m = ^^[:^^Store:]<4>::count;
template<class T> int f(T& t) { auto& [...a] = t; constexpr auto m = ^^a...[1]; return 0; } int g(Row& r){return f(r);}
EOF
for compiler in "$c" ${REFLECTION_CXX:+"$REFLECTION_CXX"}; do
    for opt in -O0 -O3; do
        "$compiler" -std=c++26 -freflection "$opt" -Werror test.cpp -o run
        ./run
        if [ "$compiler" = "$c" ]; then
            "$compiler" --native-link -std=c++26 -freflection "$opt" -Werror test.cpp -o native
            ./native
        fi
    done
    while IFS= read -r line; do
        printf '%s\n' '#include "defs.hpp"' "$line" >bad.cpp
        if "$compiler" -std=c++26 -freflection -fsyntax-only bad.cpp >err 2>&1; then
            echo "unexpected acceptance by $compiler: $line" >&2
            exit 1
        fi
        grep -q 'error:' err || { cat err >&2; exit 1; }
    done <bad.txt
done
echo 'C++26 nested reflection and pack splice tests passed'
