#!/bin/sh
set -eu
c=$(realpath "$1")
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
cd "$d"

cat >functions.cpp <<'EOF'
#include<meta>
#include<type_traits>
template<class T> constexpr T twice(T x){return x+x;}
template<class T> requires (sizeof(T)>1) constexpr T wide(T x){return x+1;}
template<class T,class U=T> constexpr U id(T x){return U(x);}
template<class T> constexpr auto len=sizeof(T);
template<class T> inline T data=4;
template<class T,int N=3> constexpr int sum=N+sizeof(T);
template<int...V> constexpr int total=(0+...+V);
constexpr auto ff=std::meta::substitute(^^twice,{^^int});
static_assert(std::meta::is_function_template(^^twice));
static_assert(std::meta::is_variable_template(^^data));
static_assert(!std::meta::is_function_template(^^data));
static_assert(std::meta::is_template(^^twice));
static_assert(!std::meta::is_class_template(^^twice));
static_assert(!std::meta::is_alias_template(^^twice));
static_assert(std::meta::identifier_of(^^twice)=="twice");
static_assert(std::meta::identifier_of(^^len)=="len");
static_assert(std::meta::is_function(ff));
static_assert(ff==^^twice<int>);
static_assert(ff!=^^twice<double>);
static_assert(ff==std::meta::reflect_function(twice<int>));
static_assert(std::meta::is_same_type(std::meta::type_of(ff),^^int(int)));
static_assert(std::meta::return_type_of(ff)==^^int);
static_assert(std::meta::has_template_arguments(ff));
static_assert(std::meta::template_of(ff)==^^twice);
static_assert(std::meta::template_arguments_of(ff)[0]==^^int);
static_assert(!std::meta::has_identifier(ff));
static_assert(!std::meta::can_substitute(^^wide,{^^char}));
static_assert(std::meta::can_substitute(^^wide,{^^int}));
static_assert(!std::meta::can_substitute(^^twice,{}));
static_assert(!std::meta::can_substitute(^^twice,{^^int,^^long}));
static_assert(std::meta::substitute(^^id,{^^int})==^^id<int,int>);
static_assert([:ff:](6)==12);
static_assert(std::meta::extract<int(*)(int)>(ff)(8)==16);
static_assert(template [:^^twice:]<int>(6)==12);
constexpr auto vi=std::meta::substitute(^^len,{^^int});
static_assert(std::meta::is_variable(vi));
static_assert(std::meta::has_template_arguments(vi));
static_assert(std::meta::template_of(vi)==^^len);
static_assert(std::meta::template_arguments_of(vi)[0]==^^int);
static_assert(!std::meta::has_identifier(vi));
static_assert(vi==^^len<int>);
static_assert(vi!=^^len<float>);
static_assert([:vi:]==4);
static_assert(template [:^^len:]<double> ==8);
static_assert(std::meta::extract<unsigned long>(vi)==4);
static_assert(std::meta::constant_of(vi)==std::meta::reflect_constant(4ul));
static_assert(std::meta::substitute(^^sum,{^^int})==^^sum<int,3>);
static_assert(std::meta::substitute(^^total,{std::meta::reflect_constant(1),std::meta::reflect_constant(2)})==^^total<1,2>);
static_assert([:^^total<1,2>:]==3);
int main(){
 constexpr auto v=std::meta::substitute(^^data,{^^int});
 [:v:]=7;
 return data<int>!=7 || [:ff:]([:v:])!=14;
}
EOF

cat >constraints.cpp <<'EOF'
#include<meta>
template<class T> constexpr T twice(T v) {return v+v;}
template<class T> constexpr auto lookup(T v) -> typename T::type {return T::value;}
template<class T> constexpr auto number = sizeof(T);
template<class T> constexpr typename T::type field = {};
template<class T> requires(sizeof(T)>1) constexpr int count = sizeof(T);
template<class T> void consume(T&&);
struct Has{using type=int;static constexpr int value=9;};
constexpr auto ff = std::meta::reflect_function(twice<int>);
static_assert(std::meta::template_of(ff)==^^twice);
static_assert(std::meta::template_arguments_of(ff)[0]==^^int);
static_assert(std::meta::has_template_arguments(ff));
static_assert(!std::meta::has_identifier(ff));
static_assert(!std::meta::can_substitute(^^twice,{^^void}));
static_assert(!std::meta::can_substitute(^^consume,{^^void}));
static_assert(!std::meta::can_substitute(^^lookup,{^^int}));
static_assert(std::meta::can_substitute(^^lookup,{^^Has}));
static_assert(!std::meta::can_substitute(^^count,{^^char}));
static_assert(std::meta::can_substitute(^^count,{^^int}));
static_assert(!std::meta::can_substitute(^^number,{}));
static_assert(!std::meta::can_substitute(^^field,{^^int}));
static_assert(std::meta::can_substitute(^^field,{^^Has}));
static_assert(std::meta::is_same_type(std::meta::type_of(^^number<char>),^^const unsigned long));
static_assert(&[:^^number<char>:]==&number<char>);
static_assert(std::meta::template_arguments_of(^^number<long>)[0]==^^long);
static_assert(std::meta::substitute(^^lookup,{^^Has})==^^lookup<Has>);
int main() {}
EOF

cat >members.cpp <<'EOF'
#include<meta>
struct Calc {
    int bias;
    template<class T> constexpr T plus(T x) const {return bias+x;}
    template<class T> static constexpr T twice(T v){return v+v;}
    template<class T> static constexpr int bytes=sizeof(T);
};
constexpr auto m=std::meta::substitute(^^Calc::plus,{^^int});
constexpr auto f=std::meta::substitute(^^Calc::twice,{^^int});
constexpr auto v=std::meta::substitute(^^Calc::bytes,{^^int});
constexpr Calc a{2};
static_assert(std::meta::is_function_template(^^Calc::plus));
static_assert(std::meta::is_variable_template(^^Calc::bytes));
static_assert(m==^^Calc::plus<int>);
static_assert(f==^^Calc::twice<int>);
static_assert(v==^^Calc::bytes<int>);
static_assert(std::meta::template_of(m)==^^Calc::plus);
static_assert(std::meta::template_of(v)==^^Calc::bytes);
static_assert(std::meta::parent_of(^^Calc::plus)==^^Calc);
static_assert(std::meta::parent_of(m)==^^Calc);
static_assert(std::meta::parent_of(v)==^^Calc);
static_assert(a.[:m:](3)==5);
static_assert([:f:](4)==8);
static_assert([:v:]==4);
int main(){ Calc o{2}; return o.[:m:](5)!=7 || [:v:]!=4; }
EOF

cat >bad.txt <<'EOF'
std::meta::substitute(^^f,{^^char})
std::meta::substitute(^^f,{^^void})
std::meta::substitute(^^f,{})
std::meta::substitute(^^n,{^^int,^^long})
std::meta::substitute(^^field,{^^int})
std::meta::identifier_of(^^f<int>)
std::meta::identifier_of(^^n<int>)
std::meta::template_arguments_of(^^f)
std::meta::reflect_function(f)
EOF

for compiler in "$c" ${REFLECTION_CXX:+"$REFLECTION_CXX"}; do
    for source in functions constraints members; do
        "$compiler" -std=c++26 -freflection -Werror -O3 "$source.cpp" -o run
        ./run
    done
    while read -r query; do
        cat >bad.cpp <<EOF
#include <meta>
template<class T> requires (sizeof(T)>1) constexpr T f(T x){return x;}
template<class T> constexpr int n=sizeof(T);
template<class T> constexpr typename T::type field={};
constexpr auto bad=$query;
EOF
        if "$compiler" -std=c++26 -freflection -fsyntax-only bad.cpp >err 2>&1; then
            echo "accepted invalid query $query" >&2
            exit 1
        fi
        grep -q 'error:' err || { cat err >&2; exit 1; }
    done <bad.txt
done
echo 'reflection function and variable template tests passed'
