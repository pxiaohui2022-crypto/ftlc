#!/bin/sh
set -eu
c=$(realpath "$(command -v "$1")")
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
cd "$d"
cat >entities.cpp <<'EOF'
#include <meta>
[[=15]] extern int g;
[[=17]] int g [[=19]]=0, h=1;
namespace N {
    [[=3]] int v=0;
    int id [[=5]] ([[=6]] int x) { return x; }
}
static_assert(std::meta::annotations_of(^^g).size()==3);
static_assert(std::meta::annotations_of(^^h).size()==1);
static_assert(std::meta::annotations_of(^^g)[1]==std::meta::annotations_of(^^h)[0]);
static_assert(std::meta::annotations_of(^^N::v).size()==1);
static_assert(std::meta::annotations_of(^^N::id).size()==1);
[[=1]] int f([[=2]] int arg, [[=3]] int);
[[=4]] int f [[=5]] ([[=6]] int y [[=7]],int z) {
    constexpr auto param=std::meta::parameters_of(^^f)[0];
    constexpr auto var=std::meta::variable_of(param);
    static_assert(var==^^y);
    static_assert(std::meta::annotations_of(param).size()==3);
    static_assert(std::meta::annotations_of(var).size()==2);
    static_assert(std::meta::annotations_of(param)[1]==std::meta::annotations_of(var)[0]);
    static_assert(std::meta::annotations_of(^^z).empty());
    return y+z;
}
static_assert(std::meta::annotations_of(^^f).size()==3);
static_assert(std::meta::extract<int>(std::meta::annotations_of(^^f)[2])==5);
static_assert(std::meta::annotations_of(std::meta::parameters_of(^^f)[1]).size()==1);
struct A {
    [[=3]] int x [[=4]][2];
    [[=4]] static inline int a=0;
    [[=8]] static int h([[=9]] int x) { return x; }
    [[=10]] int scale([[=11]] int x) const { return x; }
};
static_assert(std::meta::annotations_of(^^A::x).size()==2);
static_assert(std::meta::annotations_of(^^A::a).size()==1);
static_assert(std::meta::annotations_of(^^A::h).size()==1);
static_assert(std::meta::annotations_of(^^A::scale).size()==1);
static_assert(std::meta::extract<int>(std::meta::annotations_of(std::meta::parameters_of(^^A::scale)[0])[0])==11);
int main() {
    [[=1]] int x [[=2]]=4;
    static_assert(std::meta::annotations_of(^^x).size()==2);
    return f(1,3)-A{}.scale(N::id(x));
}
EOF
for compiler in "$c" ${REFLECTION_CXX:+"$REFLECTION_CXX"}; do
    "$compiler" -std=c++26 -freflection -Werror -O2 entities.cpp -o run
    ./run
done
reject() {
    printf '%s\n' '#include <meta>' "$1" >bad.cpp
    for compiler in "$c" ${REFLECTION_CXX:+"$REFLECTION_CXX"}; do
        if "$compiler" -std=c++26 -freflection -fsyntax-only bad.cpp >err 2>&1; then
            echo "accepted invalid annotation: $1" >&2
            exit 1
        fi
        grep -q 'error:' err || { cat err >&2; exit 1; }
    done
}
reject 'void f([[=1]] void);'
reject 'int g; void f(){ [[=1]] extern int g; }'
reject 'struct A { [[=2]] friend void f(); };'
echo 'declaration annotation tests passed'
