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
struct Point { int x; int get(int i) const {return x+i;} static int add(int i) {return i+5;} };
int plus(int n){return n+1;}
constexpr auto field=^^Point::x;
constexpr auto method=^^Point::get;
int main(){
 Point p{7};
 int Point::* f=&[:field:];
 int (Point::* g)(int) const=&[:method:];
 int (*a)(int)=&[:^^plus:];
 int (*b)(int)=&[:^^Point::add:];
 p.*f=12;
 return (p.*g)(4)!=16||a(3)!=4||b(4)!=9;
}
EOF

run <<'EOF'
#include <meta>
namespace ns {
inline constexpr int limit = 4;
const int count=3;
extern "C" int ext(int);
thread_local int tls=3;
struct H { int a; int b; };
}
int f(int n) {
 static int a=2;
 int b=1;
 constexpr auto aa=^^a;
 static_assert(std::meta::has_static_storage_duration(aa));
 static_assert(std::meta::parent_of(aa)==^^f);
 static_assert(std::meta::identifier_of(aa)=="a");
 static_assert(!std::meta::has_linkage(aa));
 static_assert(std::meta::has_automatic_storage_duration(^^n));
 static_assert(std::meta::has_automatic_storage_duration(^^b));
 static_assert(std::meta::has_external_linkage(^^ns::limit));
 static_assert(std::meta::has_internal_linkage(^^ns::count));
 static_assert(std::meta::has_c_language_linkage(^^ns::ext));
 static_assert(std::meta::has_thread_storage_duration(^^ns::tls));
 return [:aa:]+[:^^b:]+[:^^n:];
}
int main(){return f(4)!=7;}
EOF

run <<'EOF'
#include <meta>
namespace n{
constexpr int a=3;
auto b=5;
int& ref=b;
}
static_assert(std::meta::type_of(^^n::ref)==^^int&);
static_assert(std::meta::type_of(^^n::a)==^^const int);
int main(){ [:^^n::ref:]+=2; int k=3; int& r=k; [:^^r:]+=2; return k!=5 || n::b!=7;}
EOF

run <<'EOF'
#include <meta>
int f(int a,int, int x);
int f(int a,int b, int);
int f(int a,int b, int x){return a+b+x;}
int g(int a);
int g(int b);
int h(int);
int h(int d);
int i(int e);
int i(int);
static_assert(std::meta::has_identifier(std::meta::parameters_of(^^f)[0]));
static_assert(std::meta::has_identifier(std::meta::parameters_of(^^f)[1]));
static_assert(std::meta::has_identifier(std::meta::parameters_of(^^f)[2]));
static_assert(!std::meta::has_identifier(std::meta::parameters_of(^^g)[0]));
static_assert(std::meta::has_identifier(std::meta::parameters_of(^^h)[0]));
static_assert(std::meta::has_identifier(std::meta::parameters_of(^^i)[0]));
int main(){}
EOF

run <<'EOF'
#include <meta>
int f(int a);
constexpr auto p=std::meta::parameters_of(^^f)[0];
static_assert(std::meta::identifier_of(p)=="a");
int f(int b);
static_assert(!std::meta::has_identifier(p));
int f(int c) { static_assert(std::meta::variable_of(p)==^^c);return c;}
int main(){return f(0);}
EOF

run <<'EOF'
#include <meta>
struct A {
 int f(int) const noexcept;
 int g(int);
 int h(int) &;
 int i(int) &&;
};
static_assert(std::meta::type_of(^^A::f)!=std::meta::type_of(^^A::g));
static_assert(std::meta::type_of(^^A::h)!=std::meta::type_of(^^A::i));
static_assert(std::meta::is_const(std::meta::type_of(^^A::f)));
static_assert(std::meta::is_noexcept(std::meta::type_of(^^A::f)));
static_assert(std::meta::is_lvalue_reference_qualified(std::meta::type_of(^^A::h)));
static_assert(std::meta::is_rvalue_reference_qualified(^^A::i));
static_assert(std::meta::is_lvalue_reference_qualified(^^A::h));
static_assert(std::meta::is_noexcept(^^A::f));
int main(){}
EOF

run <<'EOF'
#include <meta>
struct A {int x;};
A get(const A a, const int& b, int&& r, const int* p);
constexpr auto params=std::define_static_array(std::meta::parameters_of(^^get));
static_assert(std::meta::type_of(params[0])==^^A);
static_assert(std::meta::type_of(params[1])==^^const int&);
static_assert(std::meta::type_of(params[2])==^^int&&);
static_assert(std::meta::type_of(params[3])==^^const int*);
static_assert(std::meta::return_type_of(^^get)==^^A);
static_assert(std::meta::identifier_of(params[0])=="a");
static_assert(std::meta::identifier_of(params[1])=="b");
static_assert(!std::meta::is_const(params[0]));
static_assert(!std::meta::is_const(params[1]));
static_assert(!std::meta::is_const(params[3]));
int main(){}
EOF

run <<'EOF'
#include <meta>
struct Pair {int x;double y;};
int main() {
 Pair pair{2,4};
 auto& [a,b] = pair;
 static_assert(std::meta::is_structured_binding(^^a));
 static_assert(!std::meta::is_variable(^^a));
 static_assert(!std::meta::is_structured_binding(^^pair));
 static_assert(std::meta::identifier_of(^^a)=="a");
 static_assert(std::meta::parent_of(^^a)==std::meta::current_function());
 [:^^a:]=7; return pair.x!=7;
}
EOF

run <<'EOF'
#include <meta>
int f(){
 struct L {int n;};
 using L2=L;
 enum Local { value };
 static_assert(std::meta::parent_of(^^L)==^^f);
 static_assert(std::meta::parent_of(^^L2)==^^f);
 static_assert(std::meta::parent_of(^^Local)==^^f);
 static_assert(!std::meta::is_namespace_member(^^L));
 static_assert(!std::meta::is_namespace_member(^^L2));
 static_assert(!std::meta::is_namespace_member(^^Local));
 return 0;
}
int main(){return f();}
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
reject 'int a; int& r=a; constexpr auto bad=std::meta::size_of(^^r);'
reject 'struct B { unsigned x:3; }; auto bad=&[:^^B::x:];'
reject 'struct B { int& x; }; auto bad=&[:^^B::x:];'
reject 'int f(int a); int f(int b); constexpr auto bad=std::meta::identifier_of(std::meta::parameters_of(^^f)[0]);'
reject 'struct B { int x; }; int f(){ B b{}; auto [a]=b; constexpr auto bad=std::meta::type_of(^^a); return 1; }'
echo 'reflection declaration and address tests passed'
