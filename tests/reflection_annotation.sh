#!/bin/sh
# Annotation identity, declaration reachability and reflected definitions.
set -eu
c=$(realpath "$1")
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
cd "$d"
cat >decl.cpp <<'EOF'
#include <meta>
enum class [[=2]] E { x [[=4]], y };
struct [[=5]] A;
consteval int count(std::meta::info item) {
    return std::meta::annotations_of(item).size();
}
static_assert(count(^^A)==1);
struct [[=1,=true,=5]] A { [[=E::x]] int z [[=7]], w; };
static_assert(count(^^A)==4 && count(^^const A)==4);
constexpr auto a=std::define_static_array(std::meta::annotations_of(^^A));
static_assert(std::meta::is_annotation(a[0]));
static_assert(!std::meta::is_value(a[0]));
static_assert(!std::meta::has_identifier(a[0]) && !std::meta::has_parent(a[0]));
static_assert(std::meta::type_of(a[2])==^^bool);
static_assert(std::meta::extract<bool>(a[2]));
static_assert(std::meta::extract<int>(std::meta::constant_of(a[0]))==5);
static_assert(a[0]!=a[3] && std::meta::constant_of(a[0])==std::meta::constant_of(a[3]));
static_assert(std::meta::annotations_of_with_type(^^A,^^const int).size()==3);
static_assert(std::meta::annotations_of_with_type(^^A,^^volatile int).empty());
static_assert(std::meta::extract<int>(std::meta::annotations_of_with_type(^^A,^^int)[2])==5);
#ifdef CHECK_FILTER_IDENTITY
// [meta.reflection.annotation] returns the same elements. GCC 16 currently
// gives a different identity to this element when filtering redeclarations.
static_assert(std::meta::annotations_of_with_type(^^A,^^int)[2]==a[3]);
#endif
static_assert(count(^^A::z)==2 && count(^^A::w)==1);
static_assert(std::meta::annotations_of(^^A::z)[0]==std::meta::annotations_of(^^A::w)[0]);
static_assert(std::meta::extract<E>(std::meta::annotations_of(^^A::z)[0])==E::x);
static_assert(count(^^E)==1 && count(^^E::x)==1 && count(^^E::y)==0);
namespace [[=2]] N {}
namespace [[=3]] N {}
static_assert(count(^^N)==2);
using Index [[=42]] = int;
static_assert(count(^^Index)==1 && count(^^int)==0);
struct B : [[=3]] A {};
static_assert(count(std::meta::bases_of(^^B,std::meta::access_context::unchecked())[0])==1);
int main(){}
EOF
cat >copy.cpp <<'EOF'
#include <meta>
struct X { [[=3]] int value; };
struct Y;
consteval std::meta::info make(std::meta::info x) {
    return std::meta::data_member_spec(std::meta::type_of(x),{
        .name=std::meta::identifier_of(x),.annotations=std::meta::annotations_of(x)});
}
constexpr auto a=std::meta::annotations_of(^^X::value)[0];
constexpr auto c=std::meta::constant_of(a);
constexpr auto b=std::meta::data_member_spec(^^int,{.name="other",.annotations={c,a,c}});
consteval { std::meta::define_aggregate(^^Y,{make(^^X::value),b}); }
static_assert(std::meta::annotations_of(^^Y::other).size()==3);
static_assert(std::meta::annotations_of(^^Y::other)[0]!=std::meta::annotations_of(^^Y::other)[2]);
constexpr auto d=std::meta::annotations_of(^^Y::value)[0];
static_assert(d!=a && std::meta::constant_of(d)==c);
static_assert(std::meta::extract<int>(d)==3);
int main(){Y y{5,6};return y.value!=5 || y.other!=6;}
EOF
cat >tmpl.cpp <<'EOF'
#include <meta>
template<class T> struct [[=sizeof(T)]] A { int x; };
constexpr auto a=std::meta::annotations_of(^^A<int>)[0];
constexpr auto b=std::meta::annotations_of(^^A<char>)[0];
static_assert(a!=b);
static_assert(std::meta::extract<decltype(sizeof(int))>(a)==sizeof(int));
static_assert(std::meta::extract<decltype(sizeof(int))>(b)==1);
int main(){}
EOF
"$c" -std=c++26 -freflection -DCHECK_FILTER_IDENTITY -fsyntax-only decl.cpp
for compiler in "$c" ${REFLECTION_CXX:+"$REFLECTION_CXX"}; do
    for source in decl copy tmpl; do
        "$compiler" -std=c++26 -freflection -Werror -O2 "$source.cpp" -o run
        ./run
    done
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
reject 'int v; struct [[=v]] A{};'
reject 'struct [[=3,4]] A{};'
reject 'struct [[nodiscard, =42]] A{};'
reject 'struct A{}; constexpr auto d=std::meta::data_member_spec(^^int,{.name="x",.annotations={^^A}});'
reject 'struct A; struct X{}; constexpr auto n=std::meta::annotations_of_with_type(^^X,^^A).size();'
reject 'struct A{int x;}; constexpr auto n=std::meta::annotations_of_with_type(^^A,^^A::x).size();'
reject 'struct [[=12]] A{}; constexpr auto n=std::meta::annotations_of(std::meta::annotations_of(^^A)[0]).size();'
reject 'struct [[=1]] A{}; constexpr auto n=std::meta::extract<bool>(std::meta::annotations_of(^^A)[0]);'
echo 'reflection annotation tests passed'
