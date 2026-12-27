#!/bin/sh
set -eu
c=$(realpath "$1")
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
cd "$d"

cat >objects.cpp <<'EOF'
#include <meta>
struct Point { int x; int y; };
struct Row { Point a; Point b; };
constexpr Point pts[]={{2,3},{4,5}};
constexpr Row row{{1,2},{3,4}};
Point current{11,13};
constexpr int ids[]={1,2,3};
constexpr const int& last=ids[2];
const int& extended=42;
using namespace std::meta;
constexpr auto first=reflect_object(pts[0].x);
constexpr auto other=reflect_object(pts[1].y);
static_assert(first!=other && type_of(other)==^^const int);
static_assert([:other:]==5&&[:first:]==2);
static_assert(extract<int>(other)==5);
static_assert(&extract<const int&>(other)==&pts[1].y);
static_assert(constant_of(other)==reflect_constant(5));
static_assert(constant_of(reflect_object(row.b))==reflect_constant(Point{3,4}));
static_assert(reflect_object(last)==reflect_object(ids[2]));
static_assert([:reflect_constant(extended):]==42);
static_assert(extract<const int*>(^^ids)==[:reflect_constant_array(ids):]);
constexpr auto ref=reflect_object(current.y);
static_assert(&[:ref:]==&current.y);
consteval auto part(const int& i){return reflect_object(i);}
consteval auto pointer(const int* i){return reflect_constant(i);}
static_assert(pointer(&row.b.x)==reflect_constant(&row.b.x));
static_assert(part(pts[1].y)==other);
template<const int&>struct Ref{};
template<const int*>struct Ptr{};
static_assert(template_arguments_of(^^Ref<ids[1]>)[0]==reflect_object(ids[1]));
static_assert(template_arguments_of(^^Ptr<&ids[2]>)[0]==reflect_constant(&ids[2]));
static_assert(substitute(^^Ref,{reflect_object(ids[1])})==^^Ref<ids[1]>);
static_assert(substitute(^^Ptr,{reflect_constant(&ids[2])})==^^Ptr<&ids[2]>);
consteval bool local(){
 int local=3;
 try {reflect_object(local);}
 catch (std::meta::exception&){return true;}
 return false;
}
static_assert(local());
consteval bool literal(){
 try {reflect_object("private");}
 catch (std::meta::exception&){return true;}
 return false;
}
static_assert(literal());
int main(){
 [:ref:]=9;
 const int* ptr=extract<const int*>(reflect_constant(&ids[2]));
 return current.x!=11||current.y!=9||ptr!=ids+2||*ptr!=3||[:other:]!=5;
}
EOF
cat >bad.txt <<'EOF'
constexpr int v=extract<int>(reflect_object(current.y));
constexpr int& v=extract<int&>(other);
struct S{unsigned bits:3;}; constexpr S s{3}; constexpr auto r=reflect_object(s.bits);
struct M{mutable int m;}; constexpr M m{4}; constexpr int n=extract<int>(reflect_object(m.m));
consteval auto f(){Point pt{2,3};return reflect_object(pt.y);} constexpr auto v=f();
consteval auto f(){Point pt{2,3};return reflect_constant(&pt.y);} constexpr auto v=f();
EOF
for compiler in "$c" ${REFLECTION_CXX:+"$REFLECTION_CXX"}; do
    for opt in -O0 -O3; do
        "$compiler" -std=c++26 -freflection -Werror "$opt" objects.cpp -o run
        ./run
    done
    while read -r source; do
        printf '#include "objects.cpp"\n%s\n' "$source" >bad.cpp
        if "$compiler" -std=c++26 -freflection -fsyntax-only bad.cpp >err 2>&1; then
            echo "accepted invalid subobject: $source" >&2
            exit 1
        fi
        grep -q 'error:' err || { cat err >&2; exit 1; }
        if grep -q 'internal compiler error' err; then cat err >&2; exit 1; fi
    done <bad.txt
done
echo 'reflection subobject identity and lifetime tests passed'
