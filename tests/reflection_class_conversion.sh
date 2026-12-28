#!/bin/sh
set -eu
ulimit -c 0
c=$(realpath "$(command -v "$1")")
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
cd "$d"
cat >model.hpp <<'EOF'
#include <meta>
#include <tuple>
#include <utility>
#include <vector>
using namespace std::meta;
struct Input { int n; };
struct Weight {
    int value;
    constexpr Weight(Input x) : value(2*x.n) {}
    constexpr Weight(int x) : value(x-1) {}
};
template<Weight w> struct Scale { static constexpr int factor = w.value; };
struct Explicit {
    int n;
    explicit constexpr Explicit(int x) : n(x) {}
    explicit constexpr Explicit(Input x) : n(x.n) {}
};
struct Dynamic {
    int n;
    constexpr Dynamic() : n(0) {}
    Dynamic(Input x) : n(x.n) {}
};
struct BadAddress {
    const char* p;
    constexpr BadAddress(Input) : p("invalid") {}
};
template<Explicit e> struct NeedExplicit {};
template<Dynamic d> struct NeedStatic {};
template<BadAddress a> struct NeedAddress {};
EOF
cat >main.cpp <<'EOF'
#include "model.hpp"
using Key = std::pair<std::size_t, std::size_t>;
template<Key... keys> struct Projection {
    template<class T> static constexpr int dot(const T& xs) {
        return (0 + ... + (std::get<keys.first>(xs) * int(keys.second)));
    }
};
consteval info projection(int a, int b) {
    std::vector<info> args;
    args.push_back(reflect_constant(std::pair<int,int>{1, a}));
    args.push_back(reflect_constant(std::pair<int,int>{0, b}));
    return substitute(^^Projection, args);
}
using Transform = [:projection(3, 5):];
static_assert(std::is_same_v<Transform, Projection<Key{1, 3}, Key{0, 5}>>);
static_assert(Transform::dot(std::tuple{2, 4}) == 22);
constexpr auto arg = reflect_constant(Input{7});
static_assert(can_substitute(^^Scale, {arg}));
static_assert(substitute(^^Scale, {arg}) == ^^Scale<Weight{15}>);
static_assert([:substitute(^^Scale, {reflect_constant(9)}):]::factor == 8);
static_assert(!can_substitute(^^NeedExplicit, {arg}));
static_assert(!can_substitute(^^NeedExplicit, {reflect_constant(4)}));
static_assert(!can_substitute(^^NeedStatic, {arg}));
static_assert(!can_substitute(^^NeedAddress, {arg}));
int main(int argc, char**) {
    std::tuple<int, int> values{argc, 2};
    return Transform::dot(values) != 5*argc+6;
}
EOF
cat >invalid.txt <<'EOF'
using Bad = NeedExplicit<4>;
using Bad = NeedStatic<Input{4}>;
using Bad = NeedAddress<Input{4}>;
constexpr auto bad = substitute(^^NeedExplicit,{reflect_constant(Input{1})});
constexpr auto bad = substitute(^^NeedStatic,{reflect_constant(Input{1})});
constexpr auto bad = substitute(^^NeedAddress,{reflect_constant(Input{1})});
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
        printf '%s\n' '#include "model.hpp"' "$code" >bad.cpp
        if "$compiler" -std=c++26 -freflection -fsyntax-only bad.cpp >err 2>&1; then
            echo "accepted invalid conversion in $code" >&2
            exit 1
        fi
        # GCC can locate the prohibited pointer at its constructor initializer.
        grep -Eq '(bad.cpp:2|model.hpp:[0-9]+):.*error:' err && ! grep -q 'internal compiler error' err || { cat err >&2; exit 1; }
    done <invalid.txt
done
# [temp.arg.nontype] The parameter object's copy must preserve the candidate.
cat >copy.cpp <<'EOF'
struct Source { int i; };
struct Target {
    int i;
    constexpr Target(Source x) : i(x.i) {}
    constexpr Target(const Target& x) : i(x.i + DELTA) {}
};
template<Target t> struct Tag { static constexpr int value = t.i; };
using Instance = Tag<Source{4}>;
static_assert(Instance::value == 4);
EOF
"$c" -std=c++23 -Werror -DDELTA=0 -fsyntax-only copy.cpp
if "$c" -std=c++23 -DDELTA=1 -fsyntax-only copy.cpp >err 2>&1; then
    echo 'accepted a value-changing copy of a template parameter object' >&2
    exit 1
fi
grep -q 'copy.cpp:8:.*error:' err || { cat err >&2; exit 1; }
echo 'C++26 structural class argument conversion tests passed'
