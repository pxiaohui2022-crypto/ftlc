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
constexpr std::meta::info nothing{};
static_assert(nothing==std::meta::info{});
static_assert(std::meta::info()==std::meta::info{});
static_assert(!std::meta::has_identifier(nothing) && !std::meta::has_parent(nothing));
static_assert(!std::meta::is_function(nothing) && !std::meta::is_type(nothing));
static_assert(std::meta::dealias(nothing)==nothing);
static_assert(std::meta::current_namespace()==^^::);
int main(){}
EOF

run <<'EOF'
#include <meta>
namespace ns {
constexpr auto a=std::meta::access_context::current();
static_assert(a.scope()==^^ns);
struct C {
 constexpr static auto b=std::meta::access_context::current();
 static_assert(b.scope()==^^C);
 static_assert(std::meta::current_class()==^^C);
 static int z(int k) {
  static_assert(std::meta::access_context::current().scope()==^^C::z);
  static_assert(std::meta::current_function()==^^C::z);
  static_assert(std::meta::current_namespace()==^^ns);
  consteval { static_assert(std::meta::current_function()==^^C::z); }
  return k;
 }
};
int foo(){
 static_assert(std::meta::access_context::current().scope()==^^foo);
 static_assert(std::meta::current_namespace()==^^ns);
 return 0;
}
}
int main(){return ns::C::z(ns::foo());}
EOF

run <<'EOF'
#include <meta>
namespace n { struct K{}; namespace inner {int i;} namespace a = inner; }
namespace alt=n;
static_assert(std::meta::is_namespace_alias(^^alt));
static_assert(std::meta::is_namespace(^^alt));
static_assert(^^alt!=^^n && std::meta::dealias(^^alt)==^^n);
static_assert(std::meta::identifier_of(^^n::a)=="a");
static_assert(std::meta::parent_of(^^n::a)==^^n);
static_assert(std::meta::parent_of(^^alt)==^^::);
static_assert(std::meta::dealias(^^n::a)==^^n::inner);
static_assert(std::meta::members_of(^^alt,std::meta::access_context::unchecked()).size()==3);
int main(){}
EOF

run <<'EOF'
#include <meta>
struct Base { int n; protected: int p; private: int x; };
struct D:public Base {};
struct E:private Base {};
struct U {};
constexpr auto un=std::meta::access_context::unprivileged();
constexpr auto u=std::meta::access_context::unchecked();
constexpr auto all=std::define_static_array(std::meta::nonstatic_data_members_of(^^Base,u));
static_assert(un.scope()==^^::);
static_assert(un.via(^^D).designating_class()==^^D);
static_assert(u.scope()==std::meta::info{});
static_assert(std::meta::is_accessible(all[0],un.via(^^D)));
static_assert(!std::meta::is_accessible(all[0],un.via(^^E)));
static_assert(std::meta::is_accessible(all[1],u.via(^^D)));
static_assert(!std::meta::is_accessible(all[1],un.via(^^D)));
static_assert(!std::meta::is_accessible(all[0],u.via(^^U)));
static_assert(std::meta::members_of(^^Base,u.via(^^U)).empty());
int main(){}
EOF

run <<'EOF'
#include <meta>
struct Flags { unsigned a:3; unsigned :5; unsigned b:7; unsigned :0; int c; };
constexpr auto u=std::meta::access_context::unchecked();
constexpr auto f=std::define_static_array(std::meta::members_of(^^Flags,u));
constexpr auto fs=std::define_static_array(std::meta::nonstatic_data_members_of(^^Flags,u));
static_assert(f.size()==11 && fs.size()==3);
static_assert(f[0]==fs[0] && f[2]==fs[1] && f[4]==fs[2]);
static_assert(std::meta::is_bit_field(f[1]) && !std::meta::has_identifier(f[1]));
static_assert(!std::meta::is_nonstatic_data_member(f[1]) && std::meta::is_class_member(f[1]));
static_assert(std::meta::type_of(f[1])==^^unsigned);
static_assert(std::meta::offset_of(f[1]).bytes==0 && std::meta::offset_of(f[1]).bits==3);
static_assert(std::meta::bit_size_of(f[1])==5 && std::meta::is_public(f[1]));
static_assert(std::meta::is_bit_field(f[3]) && std::meta::bit_size_of(f[3])==0);
static_assert(std::meta::offset_of(f[3]).bytes==4 && std::meta::offset_of(f[3]).bits==0);
int main(){}
EOF

run <<'EOF'
#include <meta>
struct A {
 struct Inner { int x; static constexpr int k=5; int val() const {return x;} };
 using Nested = Inner;
 using Value = const long;
 static constexpr int v=4;
 static int f(int n) { static_assert(std::meta::current_class()==^^A); return n+v; }
};
static_assert(std::meta::type_of(^^A::Inner::x)==^^int);
static_assert(std::meta::parent_of(^^A::Inner::x)==^^A::Inner);
static_assert(std::meta::is_function(^^A::Nested::val));
static_assert(std::meta::dealias(^^A::Nested)==^^A::Inner);
static_assert(std::meta::parent_of(^^A::Value)==^^A);
static_assert(std::meta::is_type_alias(^^A::Value));
static_assert(std::meta::dealias(^^A::Value)==^^const long);
static_assert(std::meta::is_const(^^A::Value));
static_assert(std::meta::is_const(^^A::v));
int main(){A::Inner i{3}; return i.[:^^A::Nested::val:]()!=3 || [:^^A::f:]([:^^A::Inner::k:])!=9;}
EOF

run <<'EOF'
#include <meta>
template<class T> struct Box { T v; static constexpr int n=2; T get() const{return v;} using type=T; };
enum Plain { yes=7, no=2 };
struct S {enum State { good,bad };};
constexpr auto u=std::meta::access_context::unchecked();
constexpr auto ms=std::define_static_array(std::meta::members_of(^^Box<int>,u));
static_assert(ms.size()==10);
static_assert(ms[0]==^^Box<int>::v);
static_assert(ms[1]==^^Box<int>::n);
static_assert(ms[2]==^^Box<int>::get);
static_assert(ms[3]==^^Box<int>::type);
static_assert(std::meta::parent_of(ms[3])==^^Box<int>);
static_assert(^^yes==^^Plain::yes);
static_assert(^^S::good==^^S::State::good);
int main() {Box<int> b{9};return b.[:ms[2]:]()!=9;}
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
reject 'constexpr auto bad=std::meta::current_function();'
reject 'constexpr auto bad=std::meta::current_class();'
reject 'constexpr auto bad=std::meta::identifier_of(std::meta::info{});'
reject 'constexpr auto bad=u.via(^^int);'
reject 'struct Incomplete; constexpr auto bad=u.via(^^Incomplete);'
reject 'struct S { unsigned :4; }; int f(S s) { return s.[:std::meta::members_of(^^S,u)[0]:]; }'
reject 'struct S { private: using Hidden=int; }; constexpr auto bad=^^S::Hidden;'
echo 'reflection scope and access tests passed'
