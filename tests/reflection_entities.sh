#!/bin/sh
set -eu
c=$(realpath "$(command -v "$1")")
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
cd "$d"
cat >ok.cpp <<'EOF'
#include <meta>
namespace lib {
int state=11;
constexpr int bias = 2;
struct Scale {
 int weight = 5;
 mutable int tag = 1;
 static inline int amount = 3;
 static constexpr int factor = 4;
 static int product(int x) { return x * factor; }
 constexpr int convert(int input = 8) const noexcept {
  static_assert(std::meta::current_class()==^^Scale);
  static_assert(std::meta::current_function()==^^Scale::convert);
  return weight + input;
 }
};
int function(int first, int second=5) { return first+second; }
int declared(int named, double, ...);
using Sig = int(int,int);
struct Result {int x;};
Result compute(int value) { return Result{value}; }
}
struct Incomplete;
enum class Choice { first };
static_assert(!std::meta::is_complete_type(^^Incomplete));
static_assert(std::meta::is_enumerable_type(^^Choice));
static_assert(std::meta::is_enumerable_type(^^lib::Scale));
static_assert(!std::meta::is_enumerable_type(^^int));
static_assert(std::meta::has_static_storage_duration(^^lib::bias));
static_assert(std::meta::is_namespace_member(^^lib::function));
static_assert(std::meta::is_class_member(^^lib::Scale::convert));
static_assert(std::meta::is_public(^^lib::Scale::weight));
constexpr auto f=^^lib::function;
constexpr auto p=std::define_static_array(std::meta::parameters_of(f));
static_assert(std::meta::parent_of(f)==^^lib);
static_assert(std::meta::identifier_of(f)=="function");
static_assert(std::meta::type_of(f)==std::meta::dealias(^^lib::Sig));
static_assert(std::meta::is_function_parameter(p[0]) && std::meta::parent_of(p[0])==f);
static_assert(std::meta::identifier_of(p[0])=="first" && std::meta::has_default_argument(p[1]));
static_assert(std::meta::parameters_of(^^lib::Sig)[0]==^^int);
static_assert(std::meta::is_vararg_function(^^lib::declared));
static_assert(std::meta::identifier_of(std::meta::parameters_of(^^lib::declared)[0])=="named");
static_assert(!std::meta::has_identifier(std::meta::parameters_of(^^lib::declared)[1]));
static_assert(std::meta::is_noexcept(^^lib::Scale::convert));
static_assert(std::meta::is_const(^^lib::Scale::convert));
static_assert(std::meta::is_mutable_member(^^lib::Scale::tag));
static_assert(std::meta::has_default_member_initializer(^^lib::Scale::tag));
static_assert(std::meta::parameters_of(^^lib::Scale::convert).size()==1);
static_assert(std::meta::parameters_of(^^lib::compute).size()==1);
static_assert(std::meta::identifier_of(std::meta::parameters_of(^^lib::compute)[0])=="value");
static_assert(std::meta::return_type_of(^^lib::compute)==^^lib::Result);
static_assert(std::meta::is_static_member(^^lib::Scale::factor));
static_assert(std::meta::identifier_of(^^lib::Scale::amount)=="amount");
static_assert(std::meta::parent_of(^^lib::Scale::factor)==^^lib::Scale);
static_assert(std::meta::type_of(^^lib::bias)==^^const int);
static_assert(lib::Scale{}.[:^^lib::Scale::convert:]()==13);
namespace n{
int f(const int k, int&, int=1) noexcept {
  constexpr auto current = std::meta::current_function();
  constexpr auto p=std::meta::parameters_of(current)[0];
  static_assert(std::meta::is_function(current));
  static_assert(std::meta::current_namespace()==^^n);
  static_assert(std::meta::parent_of(^^k)==current);
  static_assert(std::meta::parent_of(p)==current);
  static_assert(std::meta::variable_of(p)==^^k);
  static_assert(std::meta::type_of(p)==^^int);
  static_assert(std::meta::type_of(^^k)==^^const int);
  static_assert(!std::meta::is_const(p));
  static_assert(std::meta::is_variable(^^k));
  return [:std::meta::variable_of(p):];
}
}
int main(){ int i=1; if (n::f(3,i)!=3) return 1; lib::Scale s; [:^^lib::Scale::amount:]=7; int x=1; [:^^x:] = s.[:^^lib::Scale::convert:](2);
 return [:f:](x) != 12 || s.[:^^lib::Scale::product:](2)!=8 || lib::Scale::amount!=7; }
EOF
for compiler in "$c" ${REFLECTION_CXX:+"$REFLECTION_CXX"}; do
    "$compiler" -std=c++26 -freflection -O3 -Werror ok.cpp -o run
    ./run
done

reject() {
    printf '%s\n' '#include <meta>' "$1" >bad.cpp
    for compiler in "$c" ${REFLECTION_CXX:+"$REFLECTION_CXX"}; do
        if "$compiler" -std=c++26 -freflection -fsyntax-only bad.cpp >err 2>&1; then
            echo "unexpected acceptance by $compiler: $1" >&2
            exit 1
        fi
        grep -q 'error:' err || { cat err >&2; exit 1; }
    done
}
reject 'int f(int); int f(double); constexpr auto bad=^^f;'
reject 'struct C { int f(int); int f(double); }; constexpr auto bad=^^C::f;'
REFLECTION_CXX= reject 'class C { int hidden(); }; constexpr auto bad=^^C::hidden;'
reject 'class C { static int hidden; }; constexpr auto bad=^^C::hidden;'
reject 'constexpr auto bad=std::meta::parameters_of(^^int).size();'
reject 'int f(int); constexpr auto bad=std::meta::variable_of(std::meta::parameters_of(^^f)[0]);'
reject 'int f(int); constexpr auto bad=std::meta::variable_of(^^f);'
reject 'int f(int); int g() { return [:^^f:](); }'
reject 'int f(int); int g() { return [:std::meta::parameters_of(^^f)[0]:]; }'
reject 'struct X { int f(); }; struct Y {}; int main(){Y y; return y.[:^^X::f:]();}'
reject 'struct X { int f(); }; int main() {return [:^^X::f:]();}'
reject 'int f(int); int main() {return [:^^f:]("oops");}'
reject 'constexpr int k=2; int f(){ return ++[:^^k:]; }'
reject 'struct X { int f(); }; int g(const X& x){ return x.[:^^X::f:](); }'
echo 'reflection entity tests passed'
