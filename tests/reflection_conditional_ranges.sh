#!/bin/sh
set -eu
c=$(realpath "$1")
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
cd "$d"
cat >common.h <<'EOF'
#include <meta>
#include <optional>
#include <ranges>
#include <utility>
struct A{int x;int y;};
struct B{int a;int b;int c;};
constexpr auto ctx=std::meta::access_context::unchecked();
constexpr auto t=^^int;
EOF

cat >ok.cpp <<'EOF'
#include "common.h"
consteval auto related() {
    auto pairs=std::views::zip(nonstatic_data_members_of(^^A,ctx),
                              nonstatic_data_members_of(^^B,ctx));
    return std::define_static_array(std::move(pairs) | std::views::transform([](auto x){
        return std::pair(get<0>(x),get<1>(x));
    }));
}
constexpr auto members=related();
static_assert(members.size()==2 && members[1].first==^^A::y && members[0].second==^^B::a);
static_assert(!has_template_arguments(t) || template_of(t)==^^std::optional);
static_assert(t==^^int || template_of(t)==^^std::optional);
static_assert((t==^^int ? t : template_of(t))==t);
static_assert(!((t!=^^int) && template_of(t)==^^std::optional));
template<class T> constexpr bool optional_type() {
    constexpr auto q=^^T;
    if constexpr (has_template_arguments(q) && template_of(q)==^^std::optional) return true;
    else return false;
}
static_assert(!optional_type<int>() && optional_type<std::optional<int>>());
int main(){
    A a{1,2}; B b{3,4,5};
    int total=0;
    template for (constexpr auto m : members)
        total+=a.[:m.first:]*b.[:m.second:];
    return total!=11;
}
EOF
cat >invalid.txt <<'EOF'
static_assert(false || template_of(t)==^^std::optional);
static_assert(true && template_of(t)==^^std::optional);
static_assert((true?template_of(t):t)==t);
static_assert(true || std::meta::template_of(3)==^^std::optional);
bool f(){return false && template_of(t)==^^std::optional;}
EOF
for compiler in "$c" ${REFLECTION_CXX:+"$REFLECTION_CXX"}; do
    for opt in -O0 -O3; do
        "$compiler" -std=c++26 -freflection -Werror "$opt" ok.cpp -o run
        ./run
    done
    while read -r source; do
        printf '#include "common.h"\n%s\n' "$source" >bad.cpp
        if "$compiler" -std=c++26 -freflection -fsyntax-only bad.cpp >err 2>&1; then
            echo "accepted invalid query: $source" >&2
            exit 1
        fi
        grep -q 'error:' err || { cat err >&2; exit 1; }
        if grep -q 'internal compiler error' err; then cat err >&2; exit 1; fi
    done <invalid.txt
done
echo 'reflection range ownership and conditional query tests passed'
