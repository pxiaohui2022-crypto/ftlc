#!/bin/sh
# Template reflections retain the selected declaration as overloads are added.
set -eu
ulimit -c 0
c=$(realpath "$1")
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
cd "$d"
cat >defs.hpp <<'EOF'
#include <meta>
#include <type_traits>
using namespace std::meta;
struct View {
    int n;
    constexpr int sum(this const View& self, int x) { return self.n + x; }
    constexpr int sub(int x) const { return n - x; }
    static constexpr int mul(int x) { return 2*x; }
};
template<class T> constexpr int choose(short v, T) { return v+10; }
constexpr auto old = ^^choose;
template<class T> constexpr int choose(int v, T) { return v+20; }
constexpr int choose(long v, int) { return v+30; }
EOF
cat >test.cpp <<'EOF'
#include "defs.hpp"
template<class T, int K> constexpr auto at() {
    return &[:members_of(^^T, access_context::unchecked())[K]:];
}
static_assert(at<View,0>() == &View::n);
static_assert(at<View,1>() == &View::sum);
static_assert(at<View,2>() == &View::sub);
static_assert(at<View,3>() == &View::mul);
static_assert(std::is_same_v<decltype(&[:^^View::sum:]), int(*)(const View&, int)>);
static_assert(template [:old:](2,1) == 12);
static_assert(template [:old:]<int>(3,4) == 13);
static_assert(template [:old:](5L,9) == 15);
static_assert(choose(5L,9) == 35);
constexpr auto inst = substitute(old, {^^int});
static_assert([:inst:](2,1) == 12);
constexpr auto exact = &template [:old:]<int>;
constexpr int(*inferred)(short, int) = template [:old:];
static_assert(inferred(2,1) == 12 && exact(4,1) == 14);
int main() {
    int (View::*pm)(int) const = nullptr;
    pm = at<View,2>();
    View x{15};
    return (x.*pm)(1) != 14 || at<View,1>()(x,3) != 18 || exact(7,3) != 17;
}
EOF
cat >native.cpp <<'EOF'
#include "defs.hpp"
static_assert(template [:old:](2,1) == 12);
int main() {
    auto explicit_fn = &template [:old:]<int>;
    int(*deduced)(short, int) = template [:old:];
    return explicit_fn(4,3) != 14 || deduced(1,5) != 11 || choose(4,3) != 24;
}
EOF
cat >bad.txt <<'EOF'
constexpr auto ambiguous = ^^choose;
constexpr int(View::*pm)(int) = &[:^^View::sum:];
int fn(int); int(View::*pm)(int) = &fn;
constexpr int z = [:^^View::sum:](View{1},2);
constexpr auto x = [:^^View::sub:];
template<class T> int pick(int,T); constexpr auto older=^^pick; template<class T> int pick(const char*,T); int v=template [:older:]("x",1);
EOF
for compiler in "$c" ${REFLECTION_CXX:+"$REFLECTION_CXX"}; do
    for opt in -O0 -O3; do
        "$compiler" -std=c++26 -freflection "$opt" -Werror test.cpp -o test
        ./test
        if [ "$compiler" = "$c" ]; then
            "$compiler" --native-link -std=c++26 -freflection "$opt" -Werror native.cpp -o native
            ./native
        fi
    done
    while IFS= read -r source; do
        printf '%s\n' '#include "defs.hpp"' "$source" >bad.cpp
        if "$compiler" -std=c++26 -freflection -fsyntax-only bad.cpp >err 2>&1; then
            echo "unexpected acceptance by $compiler: $source" >&2
            exit 1
        fi
        grep -q 'error:' err && ! grep -q 'internal compiler error' err || { cat err >&2; exit 1; }
    done <bad.txt
done
echo 'C++26 exact template and explicit-object splice tests passed'
