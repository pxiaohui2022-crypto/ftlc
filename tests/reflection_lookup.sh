#!/bin/sh
set -eu
c=$(realpath "$1")
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
cd "$d"
cat >lookup.cpp <<'SRC'
#include <meta>
struct C { int x; };
namespace m = ::std::meta;
namespace n = m;
namespace meta {
    constexpr int is_type(int x) { return x+1; }
}
static_assert(meta::is_type(4)==5 && m::is_type(^^C));
static_assert(is_type(^^C) && identifier_of(^^C)=="C");
constexpr n::info q = ^^C;
static_assert(m::is_namespace_alias(^^m));
consteval bool check(m::info r) {return is_type(r) && size_of(r)==sizeof(C);}
static_assert(check(q));
namespace test {
    using std::meta::info, m::reflect_constant;
    constexpr info x=reflect_constant(42);
    static_assert(extract<int>(x)==42);
}
namespace other {
    using namespace n;
    consteval info f(){return ^^int;}
    static_assert(is_type(f()));
    static_assert(symbol_of(operators::op_plus)=="+");
    constexpr auto ctx=access_context::unchecked();
    static_assert(std::is_same_v<int,typename [:type_of(nonstatic_data_members_of(^^C,ctx)[0]):]>);
    namespace inner {
        struct info { int x; };
        constexpr int reflect_constant(int x) {return x+1;}
        static_assert(reflect_constant(9)==10);
    }
    static_assert(sizeof(inner::info)==sizeof(int));
    consteval bool local(){int info=3;return info==3;}
    static_assert(local());
}
consteval auto count(){
    using namespace std::meta;
    constexpr info t = ^^C;
    return nonstatic_data_members_of(t, access_context::current()).size();
}
using std::define_static_string;
constexpr auto text=define_static_string("abc");
static_assert(text[2]=='c' && count()==1);
int main() {return text[0]!='a';}
SRC
for cc in "$c" ${REFLECTION_CXX:+"$REFLECTION_CXX"}; do
    set --
    if [ "$cc" = "$c" ]; then set -- --native-link -fnative-cxx; fi
    for opt in -O0 -O3; do
        "$cc" "$@" -std=c++26 -freflection -Werror "$opt" lookup.cpp -o run
        ./run
    done
    for src in 'using std::meta::nonesuch;' 'constexpr auto x=reflect_constant(3);' \
        'namespace N {using namespace std::meta;} constexpr info x=^^int;' \
        'consteval void f(){using std::meta::info;} constexpr info y=^^int;' \
        'namespace meta {int dummy;} static_assert(meta::is_type(^^int));' \
        'namespace m=std::meta; constexpr info x=^^int;' \
        'namespace m=std::meta; constexpr m::info f(){return ^^int;}'; do
        printf '#include <meta>\n%s\nint main(){}\n' "$src" >bad.cpp
        if "$cc" "$@" -std=c++26 -freflection -c bad.cpp -o bad.o 2>err; then echo "accepted $src"; exit 1; fi
        grep -q 'error:' err
        ! grep -q 'internal compiler error' err
    done
done
