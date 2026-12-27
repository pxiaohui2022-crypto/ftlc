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
struct C {};
constexpr auto ms=std::define_static_array(std::meta::members_of(^^C,std::meta::access_context::unchecked()));
static_assert(ms.size()==6);
static_assert(std::meta::parameters_of(ms[0]).size()==0);
static_assert(std::meta::type_of(std::meta::parameters_of(ms[1])[0])==^^const C&);
static_assert(std::meta::return_type_of(ms[2])==^^C&);
static_assert(std::meta::is_function(ms[0]));
static_assert(std::meta::is_class_member(ms[0]));
static_assert(std::meta::parent_of(ms[0])==^^C);
static_assert(std::meta::is_default_constructor(ms[0]));
static_assert(std::meta::is_copy_constructor(ms[1]));
static_assert(std::meta::is_copy_assignment(ms[2]));
static_assert(std::meta::is_move_constructor(ms[3]));
static_assert(std::meta::is_move_assignment(ms[4]));
static_assert(std::meta::is_destructor(ms[5]));
int main(){}
EOF

run <<'EOF'
#include <meta>
struct Root {int id;};
struct A : private Root {
 int x=2;
 static inline int y=3;
 int f(int z=1) const {return x+z;}
private:
 int secret=6;
 static inline int hidden=11;
 int add(int r) const { return r+secret;}
protected:
 int tag=1;
public:
 using value_type=int;
 struct N {};
 enum E {red};
 static consteval bool check() {
   constexpr auto here=std::meta::access_context::current();
   return std::meta::members_of(^^A, here).size()==17;
 }
};
constexpr auto u=std::meta::access_context::unchecked();
constexpr auto p=std::meta::access_context::unprivileged();
constexpr auto ms=std::define_static_array(std::meta::members_of(^^A,u));
static_assert(ms.size()==17);
static_assert(A::check());
static_assert(ms[0]==^^A::x && ms[1]==^^A::y && ms[2]==^^A::f);
static_assert(std::meta::is_private(ms[3])&&std::meta::identifier_of(ms[3])=="secret");
static_assert(std::meta::is_protected(ms[6])&&std::meta::identifier_of(ms[6])=="tag");
static_assert(std::meta::is_type_alias(ms[7])&&ms[7]==(^^A::value_type)&&std::meta::dealias(ms[7])==^^int);
static_assert(std::meta::is_type(ms[8])&&!std::meta::is_type_alias(ms[8])&&ms[8]==^^A::N);
static_assert(std::meta::is_type(ms[9])&&!std::meta::is_type_alias(ms[9])&&ms[9]==^^A::E);
static_assert(std::meta::parent_of(ms[7])==(^^A) && std::meta::parent_of(ms[8])==^^A);
static_assert(std::meta::members_of(^^A,p).size()==13);
static_assert(std::meta::static_data_members_of(^^A,u).size()==2);
static_assert(std::meta::static_data_members_of(^^A,p).size()==1);
static_assert(std::meta::static_data_members_of(^^A,u)[1]==ms[4]);
static_assert(std::meta::subobjects_of(^^A,u).size()==4);
static_assert(std::meta::subobjects_of(^^A,p).size()==1);
static_assert(!std::meta::is_accessible(ms[4],p) && std::meta::is_accessible(ms[4],u));
static_assert(std::meta::has_inaccessible_subobjects(^^A,p));
static_assert(std::meta::has_inaccessible_bases(^^A,p));
static_assert(std::meta::has_inaccessible_nonstatic_data_members(^^A,p));
static_assert(!std::meta::has_inaccessible_subobjects(^^A,u));
static_assert(std::meta::is_default_constructor(ms[11]));
static_assert(std::meta::is_destructor(ms[16]));
int main(){ A a; a.[:ms[3]:]=9; return a.[:ms[2]:](2)!=4 || [:ms[4]:]!=11; }
EOF

run <<'EOF'
#include <meta>
namespace N {
 int a=4;
 int f(int p){return p+1;}
 struct Tag;
 namespace inner {int value;}
 using Count=int;
 static int b=2;
 int f(int);
 struct Tag {int x;};
}
namespace N { enum class Color{blue}; int h(int k){return k*2;} }
constexpr auto u=std::meta::access_context::unchecked();
constexpr auto ms=std::define_static_array(std::meta::members_of(^^N,u));
static_assert(ms.size()==8);
static_assert(ms[0]==^^N::a);
static_assert(ms[1]==^^N::f);
static_assert(ms[2]==^^N::Tag);
static_assert(ms[3]==^^N::inner);
static_assert(ms[4]==^^N::Count);
static_assert(ms[5]==^^N::b);
static_assert(ms[6]==^^N::Color);
static_assert(ms[7]==^^N::h);
static_assert(std::meta::has_internal_linkage(ms[5]));
static_assert(std::meta::has_external_linkage(ms[0]));
static_assert(std::meta::has_external_linkage(ms[1]));
int main() { return [:ms[1]:]([:ms[0]:])!=5; }
EOF

run <<'EOF'
#include <meta>
struct X {X(int); X(X&&)=default; private: static int z;};
struct Y {Y()=delete; Y(const Y&)=delete; int val=4; int f(int) const {return val;} int f(double) const {return val+3;}};
constexpr auto u=std::meta::access_context::unchecked();
constexpr auto x=std::define_static_array(std::meta::members_of(^^X,u));
constexpr auto y=std::define_static_array(std::meta::members_of(^^Y,u));
static_assert(x.size()==6);
static_assert(std::meta::is_constructor(x[0]) && !std::meta::is_default_constructor(x[0]));
static_assert(std::meta::is_move_constructor(x[1])&&std::meta::is_defaulted(x[1])&&std::meta::is_noexcept(x[1]));
static_assert(std::meta::is_private(x[2]));
static_assert(std::meta::is_deleted(x[3]) && std::meta::is_copy_constructor(x[3]));
static_assert(std::meta::is_deleted(x[4]) && std::meta::is_copy_assignment(x[4]));
static_assert(!std::meta::is_user_declared(x[5]) && std::meta::is_destructor(x[5]));
static_assert(std::meta::is_deleted(y[0]) && std::meta::is_default_constructor(y[0]));
static_assert(std::meta::is_deleted(y[1]) && std::meta::is_copy_constructor(y[1]));
static_assert(y[3]!=y[4] && std::meta::identifier_of(y[3])==std::meta::identifier_of(y[4]));
struct P { int z=11; };
struct W { int z=3; int value(int a) const {return a+z;} int value(double a) const {return int(a)+z+2;} };
struct D : P,W { };
constexpr auto w=std::define_static_array(std::meta::members_of(^^W,u));
int main() {D d;d.[:w[0]:]=5;return d.[:w[1]:](2.0)!=7 || d.[:w[2]:](2)!=9 || d.P::z!=11; }
EOF

# [expr.prim.splice] grants access to a class member designated by a splice.
# GCC 16 still applies a second access check for member function calls.
REFLECTION_CXX= run <<'EOF'
#include <meta>
class Hidden { int f(int n) const { return n + 1; } };
constexpr auto f = std::meta::members_of(^^Hidden, std::meta::access_context::unchecked())[0];
int main() { Hidden h; return h.[:f:](6) != 7; }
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
reject 'struct C; constexpr auto n=std::meta::members_of(^^C,u).size();'
reject 'constexpr auto n=std::meta::members_of(^^int,u).size();'
reject 'namespace N {} constexpr auto n=std::meta::static_data_members_of(^^N,u).size();'
reject 'struct C{}; constexpr auto x=std::meta::return_type_of(std::meta::members_of(^^C,u)[0]);'
reject 'struct C{}; constexpr auto x=std::meta::identifier_of(std::meta::members_of(^^C,u)[0]);'
# The object must be convertible to the designating class ([expr.prim.splice]).
REFLECTION_CXX= reject 'struct C { int x; }; struct D : private C {}; int f(D d) {return d.[:^^C::x:];}'
reject 'struct A {int x;}; struct B:A{}; struct C:A{}; struct D:B,C{}; int f(D d){return d.[:^^A::x:];}'
reject 'struct A {int f();}; int g(A a) {return a.[:std::meta::members_of(^^A,u)[1]:]();}'
echo 'reflection member tests passed'
