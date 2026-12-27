#!/bin/sh
set -eu
c=$(realpath "$1")
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
cd "$d"

cat >local.cpp <<'EOF'
#include <meta>
consteval auto get(std::meta::info m){return std::meta::constant_of(m);}
consteval auto read(std::meta::info m){return std::meta::extract<int>(m);}
consteval auto direct(int x){return std::meta::constant_of(^^x);}
consteval auto copy(int x){int y=x+1;return std::meta::extract<int>(^^y);}
consteval auto ref(int x){std::meta::extract<int&>(^^x)=7;return x;}
consteval auto alias(int x){int y=x;int& r=y;std::meta::extract<int&>(^^r)++;return y;}
consteval auto at_use(int x){int y=x;auto r=^^y;y=4;return std::meta::constant_of(r);}
consteval auto fixed(){constexpr int x=42;return get(^^x);}
consteval auto arr(int x){int vals[]={x,x+1};return std::meta::constant_of(^^vals);}
consteval auto ptr(int x){int vals[]={x,x+1};return std::meta::extract<const int*>(^^vals);}
static_assert(direct(5)==std::meta::reflect_constant(5));
static_assert(copy(5)==6);
static_assert(ref(1)==7);
static_assert(alias(3)==4);
static_assert(at_use(1)==std::meta::reflect_constant(4));
static_assert(fixed()==std::meta::reflect_constant(42));
static_assert([:arr(2):][1]==3);
static_assert(ptr(2)[1]==3);
template<std::meta::info X, int N> constexpr int read_value(){
    static_assert(std::meta::constant_of(X)==std::meta::reflect_constant(N));
    return std::meta::extract<int>(X);
}
template<std::meta::info X,int N> constexpr int forward_value(){return read_value<X,N>();}
template<std::meta::info X> consteval const int& read_ref(){return std::meta::extract<const int&>(X);}
consteval int local_ref(){constexpr int y=4;return read_ref<^^y>();}
static_assert(local_ref()==4);
int main(){
    constexpr int x=2;
    static_assert(std::meta::extract<int>(^^x)==2);
    static_assert(read_value<^^x,2>()==2);
    constexpr int y=9;
    return copy(1)!=2 || ptr(3)[1]!=4 || forward_value<^^y,9>()!=9;
}
EOF

cat >invalid.txt <<'EOF'
consteval auto bad(){constexpr int x=42;return std::meta::extract<int&>(^^x);}constexpr auto r=bad();
consteval auto bad(){std::meta::info m;{constexpr int y=3;m=^^y;}return get(m);}constexpr auto r=bad();
consteval auto bad(){std::meta::info m;{constexpr int y=3;m=^^y;}return std::meta::constant_of(m);}constexpr auto r=bad();
consteval auto bad(int x){int y=x+1;return std::meta::extract<double>(^^y);}constexpr auto r=bad(4);
void bad(){int x=7;++x;read_value<^^x,7>();}
EOF

reject() {
    if "$compiler" -std=c++26 -freflection -fsyntax-only bad.cpp >err 2>&1; then
        echo "accepted invalid local access $query" >&2
        exit 1
    fi
    grep -q 'error:' err || { cat err >&2; exit 1; }
}

for compiler in "$c" ${REFLECTION_CXX:+"$REFLECTION_CXX"}; do
    "$compiler" -std=c++26 -freflection -Werror -O3 local.cpp -o run
    ./run
    while read -r query; do
        cat >bad.cpp <<EOF
#include "local.cpp"
$query
EOF
        reject
    done <invalid.txt
done

# [meta.reflection.queries]/10 forbids reading an expired local even if
# its initializer was folded. GCC 16 currently accepts this example.
compiler="$c"
for query in 'std::meta::constant_of(f())' 'std::meta::extract<int>(f())' 'get(f())' 'read(f())' 'read_value<f(),42>()'; do
    cat >bad.cpp <<EOF
#include "local.cpp"
consteval auto f(){constexpr int x=42;return ^^x;}
constexpr auto r=$query;
EOF
    reject
    grep -q 'outside its lifetime' err || { cat err >&2; exit 1; }
done
echo 'local reflection lifetime tests passed'
