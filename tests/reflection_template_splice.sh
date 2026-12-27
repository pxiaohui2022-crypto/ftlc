#!/bin/sh
set -eu
c=$(realpath "$1")
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
cd "$d"

cat >splice.cpp <<'EOF'
#include <meta>
template<auto V>struct Key{};
template<auto& V>struct Ref{};
template<class T> constexpr T twice(T t){return t+t;}
template<class T> constexpr int size=sizeof(T);
struct Calc {template<class T> constexpr T triple(T t)const{return 3*t;}};
constexpr int value=2;
constexpr Calc c{};
constexpr auto rv=^^value;
constexpr auto rf=^^twice;
constexpr auto rs=^^size;
constexpr auto rm=^^Calc::triple;
template<class T,class U>constexpr int sum(T a,U b){return int(a+b);}
template<class T> requires(sizeof(T)>1) constexpr int wide(T x){return int(x);}
struct Other {template<class T>static constexpr T id(T x){return x;}};
constexpr Other o{};
Key<([:rv:])> a;
Key<[:rv:]+1> b;
Key<template [:rs:]<int>> d;
Ref<([:rv:])> e;
static_assert(template [:rf:](4)==8);
static_assert(template [:rf:]<int>(4)==8);
static_assert(template [:rs:]<int> ==4);
static_assert(c.template [:rm:]<int>(4)==12);
static_assert(c.template [:rm:](4)==12);
static_assert([:^^twice<int>:](3)==6);
static_assert(template [:^^sum:]<long>(2,3)==5);
static_assert(template [:^^sum:](2,3)==5);
static_assert(template [:^^wide:](2)==2);
static_assert(template [:^^Other::id:](2)==2);
static_assert(o.template [:^^Other::id:](2)==2);
constexpr int(*p)(int)=template [:rf:];
constexpr int(*q)(int)=template [:rf:]<int>;
static_assert(p(2)==4 && q(3)==6);
int main(){
    Calc obj{};
    Calc* ptr=&obj;
    return template [:rf:](ptr->template [:rm:](2))!=12;
}
EOF

cat >invalid.txt <<'EOF'
Key<[:rv:]> invalid;
Ref<[:rv:]> invalid;
static_assert([:rf:]<int>(4)==8);
static_assert(template [:rv:]==2);
static_assert([:rs:]<int> ==4);
static_assert(c.[:rm:]<int>(4)==12);
static_assert(template [:^^twice<int>:](3)==6);
static_assert(template [:^^wide:](char(2))==2);
static_assert(template [:rm:](3)==9);
EOF

for compiler in "$c" ${REFLECTION_CXX:+"$REFLECTION_CXX"}; do
    "$compiler" -std=c++26 -freflection -Werror -O3 splice.cpp -o run
    ./run
    while read -r query; do
        cat >bad.cpp <<EOF
#include "splice.cpp"
$query
EOF
        # GCC 16 diagnoses an omitted 'template' as -Wmissing-template-keyword.
        if "$compiler" -std=c++26 -freflection -Werror -fsyntax-only bad.cpp >err 2>&1; then
            echo "accepted invalid splice $query" >&2
            exit 1
        fi
        grep -q 'error:' err || { cat err >&2; exit 1; }
    done <invalid.txt
done
echo 'template expression splice tests passed'
