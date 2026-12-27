#!/bin/sh
set -eu
c=$(realpath "$1")
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
cd "$d"

cat >functions.cpp <<'EOF'
#include <meta>
struct S {
    S(){}
    ~S(){}
    int f(int);
    static int stat(int);
    int explicit_object(this S, int);
};
constexpr int a[]={1,2};
consteval int immediate(int x){return x;}
int removed()=delete;
constexpr auto ctx=std::meta::access_context::unchecked();
constexpr auto ctor=std::meta::members_of(^^S,ctx)[0];
constexpr auto dtor=std::meta::members_of(^^S,ctx)[1];
static_assert(std::meta::is_constructor(ctor));
static_assert(std::meta::is_destructor(dtor));
static_assert(std::meta::constant_of(^^S::stat)==^^S::stat);
static_assert(std::meta::constant_of(^^S::explicit_object)==^^S::explicit_object);
static_assert(std::meta::constant_of(^^immediate)==^^immediate);
static_assert(std::meta::reflect_function(immediate)==^^immediate);
static_assert(std::meta::constant_of(^^a)==std::meta::reflect_constant_array(a));
static_assert(std::meta::constant_of(std::meta::reflect_object(a))==std::meta::reflect_constant_array(a));
int main(){return [:std::meta::constant_of(^^a):][1]!=2;}
EOF

for compiler in "$c" ${REFLECTION_CXX:+"$REFLECTION_CXX"}; do
    "$compiler" -std=c++26 -freflection -Werror -O3 functions.cpp -o run
    ./run
    for query in 'constant_of(^^S::f)' 'constant_of(ctor)' 'constant_of(dtor)' \
                 'constant_of(^^removed)' 'reflect_function(removed)'; do
        cat >bad.cpp <<EOF
#include "functions.cpp"
constexpr auto r=std::meta::$query;
EOF
        if "$compiler" -std=c++26 -freflection -fsyntax-only bad.cpp >err 2>&1; then
            echo "accepted invalid query $query" >&2
            exit 1
        fi
        grep -q 'error:' err || { cat err >&2; exit 1; }
    done
done
echo 'constant_of reflection tests passed'
