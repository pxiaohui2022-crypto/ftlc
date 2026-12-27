#!/bin/sh
set -eu
c=$(realpath "$1")
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
cd "$d"

cat >ranges.cpp <<'EOF'
#include <meta>
#include <initializer_list>
#include <array>
#include <span>
#include <string_view>
#include <type_traits>
struct Range {
 const int* ptr;
 int n;
 constexpr unsigned long size()const{return n;}
 constexpr auto begin()const{return ptr;}
 constexpr auto end()const{return ptr+n;}
};
struct Fixed {
 const int* ptr;
 constexpr auto begin()const{return ptr;}
 constexpr auto end()const{return ptr+3;}
 constexpr unsigned long size()const{return 3;}
};
struct Chars {
 const char* p;
 constexpr auto begin()const{return p;}
 constexpr auto end()const{return p+2;}
};
constexpr int values[]={3,5,7};
constexpr auto a=std::define_static_array(std::initializer_list<int>{3,5,7});
constexpr auto b=std::define_static_array(Range{values,3});
constexpr auto f=std::define_static_array(Fixed{values});
constexpr auto s=std::define_static_string(Chars{"abc"});
static_assert(s[1]=='b' && s[2]==0);
static_assert(std::is_same_v<decltype(f),const std::span<const int,3>>);
static_assert(f[2]==7);
static_assert(std::define_static_array(std::initializer_list<int>{}).empty());
constexpr auto c=std::meta::reflect_constant_array(Range{values,3});
static_assert(c==std::meta::reflect_constant_array(values));
static_assert(a.size()==3&&a[1]==5&&b[2]==7);
static_assert(std::is_same_v<decltype(a),const std::span<const int>>);
static_assert(std::is_same_v<decltype(b),const std::span<const int>>);
consteval auto prepare(int n){int local[]={n,n+1};return std::define_static_array(Range{local,2});}
static_assert(prepare(5)[1]==6);
int main(){auto span=prepare(8);return span[0]!=8||span[1]!=9||b[1]!=5;}
EOF

cat >invalid.txt <<'EOF'
std::define_static_array(Bad{})
std::define_static_array(OnlyBegin{})
std::define_static_array(Fake{a,3})
std::define_static_array(NotConst{})
std::define_static_array(R{runtime,2})
std::define_static_string(R{a,3})
std::meta::reflect_constant_array(std::initializer_list<int>{runtime[0]})
EOF
for compiler in "$c" ${REFLECTION_CXX:+"$REFLECTION_CXX"}; do
    "$compiler" -std=c++26 -freflection -Werror -O3 ranges.cpp -o run
    ./run
    while read -r query; do
        cat >bad.cpp <<EOF
#include <meta>
#include <initializer_list>
constexpr int a[]={1,2,3};
struct Bad { constexpr int begin()const{return 1;} constexpr int end()const{return 3;} };
struct OnlyBegin {constexpr auto begin() const{return a;}};
struct NotConst {auto begin() const{return a;} auto end() const{return a+3;}};
struct Fake {const int* p; int n;};
struct R {const int* p;int n;constexpr auto begin()const{return p;} constexpr auto end()const{return p+n;}};
int runtime[]={1,2};
constexpr auto result=$query;
EOF
        if "$compiler" -std=c++26 -freflection -fsyntax-only bad.cpp >err 2>&1; then
            echo "accepted invalid range $query" >&2
            exit 1
        fi
        grep -q 'error:' err || { cat err >&2; exit 1; }
    done <invalid.txt
done
echo 'pointer range reflection tests passed'
