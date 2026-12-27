#!/bin/sh
set -eu
c=$(realpath "$1")
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
cd "$d"

cat >paths.cpp <<'EOF'
#include <meta>
#include <type_traits>
using namespace std::meta;
union U{int x;int y;};
union V{U a;U b;};
struct Row{int k;V v;};
constexpr U a{.x=3};
constexpr Row data[]={{2,{.a={.x=4}}},{3,{.b={.y=5}}}};
constexpr auto px=&a.x,py=&a.y;
constexpr const int& ry=a.y;
static_assert(px==py&&*px==3 && &ry==px);
static_assert(reflect_object(a.x)!=reflect_object(a.y));
static_assert(reflect_object(a.y)==reflect_object(ry));
static_assert(reflect_constant(px)!=reflect_constant(py));
static_assert(reflect_constant(py)==reflect_constant(&a.y));
static_assert(&[:reflect_object(a.y):]==px);
static_assert([:reflect_object(a.x):]==3);
static_assert([:reflect_object(data[1].v.b.y):]==5);
static_assert(reflect_object(data[1].v.a.y)!=reflect_object(data[1].v.b.y));
static_assert(reflect_constant(&data[1].v.a.y)!=reflect_constant(&data[1].v.b.y));
static_assert(extract<const int*>(reflect_constant(py))==px);
static_assert(*extract<const int*>(reflect_constant(px))==3);
template<const int*>struct P{};
template<const int&>struct R{};
static_assert(!std::is_same_v<P<px>,P<py>>);
static_assert(!std::is_same_v<R<a.x>,R<a.y>>);
static_assert(template_arguments_of(^^P<py>)[0]==reflect_constant(py));
static_assert(template_arguments_of(^^R<a.y>)[0]==reflect_object(a.y));
static_assert(substitute(^^R,{reflect_object(a.y)})==^^R<a.y>);
static_assert(substitute(^^P,{reflect_constant(&a.y)})==^^P<py>);
consteval auto ptr(const int* p){return reflect_constant(p);}
consteval auto obj(const int& x){return reflect_object(x);}
static_assert(ptr(py)==reflect_constant(py));
static_assert(obj(a.y)==reflect_object(a.y));
int main(){ return &[:reflect_object(a.y):]!=px||[:reflect_object(data[1].v.b.y):]!=5; }
constexpr U z[]={{.x=1},{.y=7}};
constexpr const void* vp=py;
static_assert(extract<const void*>(reflect_constant(vp))==px);
struct Holder{const int* p;};
static_assert(reflect_constant(Holder{px})!=reflect_constant(Holder{py}));
static_assert(*[:reflect_constant(Holder{px}):].p==3);
union W{int a[3];int b[3];};
constexpr W w{.a={1,2,3}};
static_assert(&w.a[2]==&w.b[2] && [:reflect_object(w.a[2]):]==3);
struct M{mutable int m;};
constexpr M m{4};
EOF

cat >bad.txt <<'EOF'
constexpr int n=*py;
constexpr int n=ry;
constexpr int n=*(&z[0].x+1);
constexpr int n=[:reflect_object(a.y):];
constexpr int n=[:reflect_object(data[1].v.a.y):];
constexpr int n=[:reflect_object(w.b[2]):];
constexpr int n=*[:reflect_constant(py):];
constexpr int n=*extract<const int*>(reflect_constant(&data[1].v.a.y));
constexpr int n=extract<int>(reflect_object(a.y));
constexpr auto n=constant_of(reflect_object(a.y));
constexpr int n=*[:reflect_constant(Holder{py}):].p;
constexpr auto n=constant_of(reflect_object(m.m));
constexpr int n=*[:reflect_constant(&m.m):];
consteval auto f(){int x=4;union L{int* p;long v;};L q{.p=&x};return reflect_constant(q);} constexpr auto n=f();
EOF

# An inactive pointer's old representation does not participate in
# template-argument equivalence. GCC 16.2 ICEs on the direct NTTP variant.
cat >ended.cpp <<'EOF'
#include <meta>
#include <type_traits>
union Item{const int* p;char c;};
template<Item>struct Key{};
constexpr Item make(){int n=7;Item item{.p=&n};item.c=3;return item;}
static_assert(std::is_same_v<Key<make()>,Key<Item{.c=3}>>);
static_assert(std::meta::reflect_constant(make())==std::meta::reflect_constant(Item{.c=3}));
EOF
"$c" -std=c++26 -freflection -Werror -fsyntax-only ended.cpp

for compiler in "$c" ${REFLECTION_CXX:+"$REFLECTION_CXX"}; do
    for opt in -O0 -O3; do
        "$compiler" -std=c++26 -freflection -Werror "$opt" paths.cpp -o run
        ./run
    done
    while read -r source; do
        printf '#include "paths.cpp"\n%s\n' "$source" >bad.cpp
        if "$compiler" -std=c++26 -freflection -fsyntax-only bad.cpp >err 2>&1; then
            echo "accepted invalid member access: $source" >&2
            exit 1
        fi
        grep -q 'error:' err || { cat err >&2; exit 1; }
        if grep -q 'internal compiler error' err; then cat err >&2; exit 1; fi
    done <bad.txt
done
echo 'reflected union address, identity and lifetime tests passed'
