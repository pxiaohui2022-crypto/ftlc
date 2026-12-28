#!/bin/sh
set -eu
c=$(realpath "$(command -v "$1")")
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
cd "$d"
run() {
    cat >ok.cpp
    for compiler in "$c" ${REFLECTION_CXX:+"$REFLECTION_CXX"}; do
        "$compiler" -std=c++26 -freflection -O3 -Werror ok.cpp -o run
        ./run
    done
}

run <<'EOF'
#include <meta>
struct Box {
 int operator+(int) const;
 int operator()(int);
 int operator[](int) const;
};
constexpr auto plus = std::meta::operator_of(^^Box::operator+);
static_assert(plus == std::meta::operators::op_plus);
static_assert(std::meta::operator_of(^^Box::operator())==std::meta::op_parentheses);
static_assert(std::meta::symbol_of(plus)=="+");
static_assert(std::meta::u8symbol_of(std::meta::operator_of(^^Box::operator[]))==u8"[]");
consteval bool ok(std::meta::info x){return std::meta::symbol_of(std::meta::operator_of(x))=="+";}
static_assert(ok(^^Box::operator+));
int main(){return int(plus)!=12;}
EOF

run <<'EOF'
#include <meta>
namespace n {
struct Number{
    operator bool() const;
};
Number operator+(Number,Number);
}
static_assert(std::meta::is_operator_function(^^n::operator+));
static_assert(std::meta::operator_of(^^n::operator+)==std::meta::op_plus);
static_assert(std::meta::is_conversion_function(^^n::Number::operator bool));
static_assert(!std::meta::has_identifier(^^n::operator+));
static_assert(std::meta::is_enumerator(^^std::meta::operators::op_plus));
static_assert(std::meta::identifier_of(^^std::meta::operators::op_plus)=="op_plus");
static_assert(std::meta::type_of(^^std::meta::operators::op_plus)==^^std::meta::operators);
static_assert(std::meta::enumerators_of(^^std::meta::operators).size()==44);
static_assert(sizeof(std::meta::operators)==sizeof(int));
int main(){std::meta::operators e=std::meta::op_plus;return e!=std::meta::op_plus;}
EOF

run <<'EOF'
#include <meta>
struct S {
 void *operator new(unsigned long);
 void operator delete(void *);
 int operator<<(int) const;
 int operator<(int) const;
 int operator,(int) const;
};
static_assert(std::meta::operator_of(^^S::operator new)==std::meta::op_new);
static_assert(std::meta::operator_of(^^S::operator delete)==std::meta::op_delete);
static_assert(std::meta::operator_of(^^S::operator<<)==std::meta::op_less_less);
static_assert(std::meta::operator_of(^^S::operator<)==std::meta::op_less);
static_assert(std::meta::operator_of(^^S::operator,)==std::meta::op_comma);
static_assert(std::meta::symbol_of(std::meta::op_spaceship)=="<=>");
int main(){}
EOF

run <<'EOF'
#include <meta>
struct X {
 template<class T> X(T);
 template<class T> operator T() const;
 template<class T> X operator+(T) const;
};
constexpr auto ms = std::define_static_array(std::meta::members_of(^^X, std::meta::access_context::unchecked()));
static_assert(std::meta::operator_of(ms[2])==std::meta::op_plus);
int main(){}
EOF

run <<'EOF'
#include <meta>
using namespace std::meta;
struct Plain { int operator co_await(); };
struct Generic { template<class T> int operator co_await(); };
struct Value {};
int operator co_await(Value);
static_assert(operator_of(^^Plain::operator co_await) == op_co_await);
static_assert(operator_of(^^Generic::operator co_await) == op_co_await);
static_assert(operator_of(^^operator co_await) == op_co_await);
static_assert(is_operator_function(^^Plain::operator co_await));
static_assert(is_operator_function_template(^^Generic::operator co_await));
static_assert(!has_identifier(^^Plain::operator co_await));
static_assert(!has_identifier(^^Generic::operator co_await));
static_assert(display_string_of(^^Plain::operator co_await) == "int Plain::operator co_await()");
int main(){}
EOF

reject() {
    printf '%s\n' '#include <meta>' 'constexpr auto u = std::meta::access_context::unchecked();' "$1" >bad.cpp
    for compiler in "$c" ${REFLECTION_CXX:+"$REFLECTION_CXX"}; do
        if "$compiler" -std=c++26 -freflection -fsyntax-only bad.cpp >err 2>&1; then
            echo "unexpected acceptance by $compiler: $1" >&2
            exit 1
        fi
        grep -q 'error:' err || { cat err >&2; exit 1; }
    done
}

reject 'constexpr auto bad=std::meta::symbol_of(std::meta::operators{});'
reject 'constexpr auto bad=std::meta::u8symbol_of(static_cast<std::meta::operators>(45));'
reject 'constexpr auto bad=std::meta::symbol_of(1);'
reject 'constexpr auto bad=std::meta::operator_of(^^int);'
reject 'int f(); constexpr auto bad=std::meta::operator_of(^^f);'
reject 'struct X{int operator+(int); int operator+(double);}; constexpr auto bad=^^X::operator+;'
reject 'constexpr auto bad=^^std::meta::op_plus;'
echo 'reflection operator tests passed'
