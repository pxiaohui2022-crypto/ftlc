#!/bin/sh
set -eu
c=$(realpath "$1")
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
cd "$d"
cat >ranges.cpp <<'SRC'
#include <meta>
#include <array>
#include <vector>
#include <span>

struct C { int x; double y; long z; };
enum class E { X, Y, Z };
template<class T> struct Box { T x; };
using namespace std::meta;
constexpr auto ctx=access_context::unchecked();
static_assert(std::is_same_v<decltype(enumerators_of(^^E)), std::vector<info>>);
constexpr auto list=std::define_static_array(enumerators_of(^^E));
static_assert(std::is_same_v<decltype(list), const std::span<const info>>);
static_assert(list.size()==3 && list[1]==^^E::Y && list.front()==^^E::X && list.back()==^^E::Z);
consteval auto filter(info c){
    std::vector<info> out;
    for (auto f : nonstatic_data_members_of(c,ctx))
        if (is_integral_type(type_of(f))) out.push_back(f);
    return out;
}
constexpr auto fields=std::define_static_array(filter(^^C));
static_assert(fields.size()==2 && fields[0]==^^C::x && fields[1]==^^C::z);
consteval bool independent(){
    auto x=enumerators_of(^^E);
    auto y=x;
    x.pop_back();
    x[0]=^^int;
    return x.size()==2 && y.size()==3 && y.front()==^^E::X && x.front()==^^int;
}
static_assert(independent());
consteval auto promote(info c) {
    auto v=nonstatic_data_members_of(c,ctx);
    return std::define_static_array(v);
}
static_assert(promote(^^C).back()==^^C::z);
static_assert(nonstatic_data_members_of(^^C,ctx).at(2)==^^C::z);
constexpr std::array<info,1> args={^^int};
constexpr info types[]={^^int,^^long};
static_assert(substitute(^^Box,args)==(^^Box<int>) && common_type(types)==^^long);
consteval auto make(){
    std::vector<info> v{^^int};
    auto box = substitute(^^Box,v);
    v.push_back(^^long);
    return box==(^^Box<int>) && common_type(v)==^^long;
}
static_assert(make());
static long evaluate(const C& c){
    long n=0;
    template for (constexpr auto f : fields) n+=c.[:f:];
    return n;
}
int main(){return evaluate({11,0.5,31})!=42;}
SRC
for cc in "$c" ${REFLECTION_CXX:+"$REFLECTION_CXX"}; do
    set --
    if [ "$cc" = "$c" ]; then set -- --native-link -fnative-cxx; fi
    for opt in -O0 -O3; do
        "$cc" "$@" -std=c++26 -freflection -Werror "$opt" ranges.cpp -o run
        ./run
    done
    for src in 'constexpr auto escaped=std::meta::enumerators_of(^^E);' \
        'constexpr auto v=std::define_static_array(std::meta::enumerators_of(^^E)); static_assert(v[3]==^^E::Z);' \
        'static_assert(std::meta::enumerators_of(^^E)[2]==^^E::X);' \
        'static_assert(std::meta::substitute(^^Box,std::array<int,1>{42})==^^Box<int>);' \
        'consteval bool bad(){auto v=std::meta::enumerators_of(^^E); v.clear();return v.at(1)==^^E::Y;} static_assert(bad());'; do
        printf '#include <meta>\n#include <array>\nenum class E{X,Y,Z}; template<class T> struct Box{};\n%s\nint main(){}\n' "$src" >bad.cpp
        if "$cc" "$@" -std=c++26 -freflection -c bad.cpp -o bad.o 2>err; then echo "accepted $src"; exit 1; fi
        grep -q 'error:' err
        ! grep -q 'internal compiler error' err
    done
done
