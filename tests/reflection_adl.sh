#!/bin/sh
set -eu
c=$(realpath "$1")
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
cd "$d"

cat >base.h <<'EOF'
#include <array>
#include <meta>
#include <string>
#include <type_traits>
struct Pair { int left; int right; };
constexpr auto ctx=std::meta::access_context::unchecked();
struct Label { int id; std::string name; };
constexpr Label first{3,"ab"};
constexpr std::string word="abcd";
constexpr std::string show(Label v) {
    std::string out;
    template for (constexpr auto m : define_static_array(nonstatic_data_members_of(^^Label,ctx))) {
        out += identifier_of(m);
        if constexpr (type_of(m)==^^int) out += std::string(v.[:m:],'!');
        else out += v.[:m:];
    }
    return out;
}
EOF

cat >ok.cpp <<'EOF'
#include "base.h"
constexpr auto fields=define_static_array(nonstatic_data_members_of(^^Pair,ctx));
constexpr auto storage=reflect_constant_array(nonstatic_data_members_of(^^Pair,ctx));
static_assert(fields.size()==2 && fields[1]==^^Pair::right);
static_assert(std::meta::extract<const std::meta::info*>(storage)==fields.data());
constexpr auto text=define_static_string(std::array{'a','b'});
static_assert(text[0]=='a' && text[2]=='\0');

namespace mine {
    struct C {};
    constexpr auto define_static_array(C){return 54;}
}
static_assert(define_static_array(mine::C{})==54);
template<class T> constexpr int sum(T obj) {
    static constexpr std::meta::info args[]={^^T::left,^^T::right};
    int n=0;
    template for (constexpr std::meta::info m : args) n+=obj.[:m:];
    return n;
}
static_assert(sum(Pair{3,6})==9);
template<std::size_t N> struct Key {
    char s[N]{};
    constexpr Key(const char (&x)[N]) { for (std::size_t i=0;i<N;++i) s[i]=x[i]; }
};
template<Key name> struct Tag {};
using A=[:substitute(^^Tag,{std::meta::reflect_constant_string("abc")}):];
using B=[:substitute(^^Tag,{std::meta::reflect_constant_string("xyz")}):];
static_assert(std::is_same_v<A,Tag<"abc">> && !std::is_same_v<A,B>);
template<std::size_t N> struct OnlyDirect {
    char s[N]{};
    explicit constexpr OnlyDirect(const char (&)[N]) {}
};
template<OnlyDirect name> struct DirectTag {};
static_assert(!can_substitute(^^DirectTag,{std::meta::reflect_constant_string("abc")}));
static_assert(!can_substitute(^^Tag,{std::meta::reflect_constant_array(std::array{1,2})}));
static_assert(show(first)=="id!!!nameab" && word=="abcd");
int main(){
    Label other{2,"xyz"};
    return show(first)!="id!!!nameab" || show(other)!="id!!namexyz" ||
           word.size()!=4 || sum(Pair{4,5})!=9;
}
EOF

cat >invalid.txt <<'EOF'
constexpr int a[]={1,2}; constexpr auto q=define_static_array(a);
constexpr auto q=reflect_constant_array(std::array{1,2});
constexpr auto q=::define_static_array(std::array{1,2});
constexpr auto q=reflect_constant_string(std::array{'a','b'});
static_assert(show(first)=="id!!nameab");
static_assert(word=="wrong");
constexpr std::string too_long="012345678901234567890123456789";
constexpr Label too_long{4,"012345678901234567890123456789"};
EOF
for compiler in "$c" ${REFLECTION_CXX:+"$REFLECTION_CXX"}; do
    for opt in -O0 -O3; do
        "$compiler" -std=c++26 -freflection -Werror "$opt" ok.cpp -o run
        ./run
    done
    while read -r source; do
        printf '#include "base.h"\n%s\n' "$source" >bad.cpp
        if "$compiler" -std=c++26 -freflection -fsyntax-only bad.cpp >err 2>&1; then
            echo "accepted invalid expression: $source" >&2
            exit 1
        fi
        grep -q 'error:' err || { cat err >&2; exit 1; }
        if grep -q 'internal compiler error' err; then cat err >&2; exit 1; fi
    done <invalid.txt
done
echo 'reflection ADL, local arrays and serialization tests passed'
