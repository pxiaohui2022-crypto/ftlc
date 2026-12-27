#!/bin/sh
set -eu
c=$(realpath "$1")
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
cd "$d"

cat >objects.cpp <<'EOF'
#include <meta>
#include <type_traits>
struct Point { int x; int y; };
constexpr int c=4;
int x=5;
constexpr int twice(int x){return x*2;}
constexpr auto ro=std::meta::reflect_object(x);
constexpr auto rc=std::meta::reflect_object(c);
constexpr auto rf=std::meta::reflect_function(twice);
constexpr auto rp=std::meta::reflect_constant(Point{4,5});
static_assert(ro!=^^x);
static_assert(rf==^^twice);
static_assert(std::meta::is_object(ro));
static_assert(!std::meta::is_variable(ro));
static_assert(std::meta::is_object(rp));
static_assert(!std::meta::is_value(rp));
static_assert(std::meta::is_function(rf));
static_assert(std::meta::type_of(ro)==^^int);
static_assert(std::meta::type_of(rc)==^^const int);
static_assert(std::meta::type_of(rp)==^^const Point);
static_assert(std::meta::type_of(rf)==^^int(int));
static_assert(&std::meta::extract<int&>(ro)==&x);
static_assert(&std::meta::extract<const int&>(rc)==&c);
static_assert(std::meta::extract<const Point&>(rp).x==4);
static_assert(std::meta::extract<Point>(rp).y==5);
static_assert(std::meta::extract<int(*)(int)>(rf)(7)==14);
static_assert([:rp:].y==5);
static_assert([:rf:](8)==16);
static_assert(&[:ro:]==&x);
static_assert(rp==std::meta::reflect_constant(Point{4,5}));
static_assert(rp!=std::meta::reflect_constant(Point{5,5}));
int main(){[:ro:]=9; return x!=9;}
static_assert(std::meta::constant_of(^^c)==std::meta::reflect_constant(4));
static_assert(std::meta::constant_of(rp)==rp);
static_assert(std::meta::constant_of(^^twice)==rf);
static_assert(std::meta::object_of(^^x)==ro);
static_assert(std::meta::object_of(ro)==ro);
static_assert(std::meta::reflect_object([:rp:])==rp);
static_assert(std::meta::reflect_function(*&twice)==rf);
static_assert(!std::meta::has_identifier(rp) && !std::meta::has_parent(rp));
static_assert(std::meta::extract<const int*>(std::meta::reflect_constant(&x))==&x);
EOF

cat >members.cpp <<'EOF'
#include<meta>
struct Point{int x; int y;};
struct Holder{int* p;};
struct Member { unsigned a:3; int y; constexpr int f(int n) const noexcept{return y+n;} static int id(int n){return n;} };
constexpr Point p{2,4};
constexpr int const_global = 2;
int mutable_global;
constexpr auto rp = std::meta::reflect_constant(p);
constexpr auto h = std::meta::reflect_constant(Holder{&mutable_global});
constexpr int f(int n) noexcept{return n*2;}
consteval auto copy(std::meta::info i) {return std::meta::extract<Point>(i);}
consteval auto read(std::meta::info i) {return std::meta::extract<const Point&>(i).x;}
consteval int call(std::meta::info i) {return std::meta::extract<int(*)(int)>(i)(10);}
static_assert(std::meta::extract<Holder>(h).p == &mutable_global);
static_assert(std::meta::reflect_constant(Holder{&mutable_global}) == h);
static_assert(std::meta::extract<int>(^^const_global)==2);
static_assert(std::meta::constant_of(^^const_global)==std::meta::reflect_constant(2));
static_assert(std::meta::extract<Point>(^^p).x==2);
static_assert(std::meta::extract<const Point&>(^^p).x==2);
static_assert(std::meta::extract<int(*)(int)>(^^f)(4)==8);
static_assert(std::meta::extract<int(*)(int) noexcept>(^^f)(4)==8);
static_assert(std::meta::extract<int(*)(int)>(^^Member::id)==&Member::id);
static_assert(std::meta::extract<int Member::*>(^^Member::y)==&Member::y);
static_assert(std::meta::extract<int(Member::*)(int)const>(^^Member::f)==&Member::f);
static_assert(std::meta::extract<int(Member::*)(int)const noexcept>(^^Member::f)==&Member::f);
static_assert(std::meta::reflect_constant(42)==std::meta::constant_of(std::meta::reflect_constant(42)));
static_assert(copy(rp).x==2);
static_assert(read(rp)==2);
static_assert(call(^^f)==20);
static_assert(std::meta::type_of(std::meta::reflect_object(p))==^^const Point);
static_assert(std::meta::type_of(std::meta::reflect_object(mutable_global))==^^int);
static_assert(&std::meta::extract<const int&>(std::meta::reflect_object(mutable_global))==&mutable_global);
static_assert(std::meta::reflect_constant(&mutable_global)==std::meta::reflect_constant(&mutable_global));
static_assert(&[:std::meta::reflect_object(mutable_global):]==&mutable_global);
static_assert(&[:std::meta::reflect_object(const_global):]==&const_global);
static_assert(std::meta::reflect_function(f)==^^f);
static_assert(std::meta::reflect_function(Member::id)==^^Member::id);
static_assert(std::meta::size_of(std::meta::reflect_object(p))==sizeof(Point));
int main() {
  auto pfn=std::meta::extract<int(*)(int)>(^^f);
  int& ref=std::meta::extract<int&>(std::meta::reflect_object(mutable_global));
  ref=8;
  auto cp=std::meta::extract<Point>(rp);
  cp.x=9;
  Member m{0,4};
  return pfn(mutable_global)!=16 || m.*std::meta::extract<int Member::*>(^^Member::y)!=4 || [:rp:].x!=2 || cp.x!=9;
}
EOF

cat >arguments.cpp <<'EOF'
#include<meta>
struct P { int a; int b; };
template<P A>struct Point{};
template<int& R>struct Ref{};
template<int* Ptr>struct Address{};
template<auto X>struct Auto{};
template<int(*F)(int)>struct Call{};
template<int(&F)(int)>struct CallRef{};
template<const P& R>struct RPoint{};
constexpr int f(int x){return x*2;}
int x;
constexpr P p{1,2};
constexpr auto rc=std::meta::reflect_constant(p);
constexpr auto rx=std::meta::reflect_object(x);
constexpr auto rf=std::meta::reflect_function(f);
static_assert(std::meta::substitute(^^Point,{rc})==^^Point<p>);
static_assert(std::meta::substitute(^^Point,{^^p})==^^Point<p>);
static_assert(std::meta::substitute(^^Auto,{rc})==^^Auto<p>);
static_assert(std::meta::substitute(^^Auto,{std::meta::reflect_constant(&x)})==^^Auto<&x>);
static_assert(std::meta::substitute(^^Ref,{rx})==^^Ref<x>);
static_assert(std::meta::substitute(^^Ref,{^^x})==^^Ref<x>);
static_assert(std::meta::substitute(^^Address,{std::meta::reflect_constant(&x)})==^^Address<&x>);
static_assert(std::meta::substitute(^^Call,{rf})==^^Call<f>);
static_assert(std::meta::substitute(^^CallRef,{rf})==^^CallRef<f>);
static_assert(std::meta::substitute(^^RPoint,{std::meta::reflect_object(p)})==^^RPoint<p>);
static_assert(std::meta::template_arguments_of(^^Point<p>)[0]==rc);
static_assert(std::meta::template_arguments_of(^^Ref<x>)[0]==rx);
static_assert(std::meta::template_arguments_of(^^Address<&x>)[0]==std::meta::reflect_constant(&x));
static_assert(std::meta::template_arguments_of(^^Call<f>)[0]==std::meta::reflect_constant(&f));
static_assert(std::meta::template_arguments_of(^^CallRef<f>)[0]==rf);
static_assert(std::meta::template_arguments_of(^^RPoint<p>)[0]==std::meta::reflect_object(p));
static_assert(!std::meta::can_substitute(^^Ref,{std::meta::reflect_constant(2)}));
static_assert(!std::meta::can_substitute(^^Address,{rx}));
static_assert(!std::meta::can_substitute(^^Point,{rx}));
static_assert(!std::meta::can_substitute(^^Ref,{^^f}));
static_assert(!std::meta::can_substitute(^^Ref,{^^p}));
int main() {}
EOF

cat >bad.txt <<'EOF'
reflect_function(&f)
reflect_function(x)
reflect_object(4)
reflect_object(f)
reflect_object("x")
reflect_constant(Bad{1})
reflect_constant(Text{"x"})
extract<int>(ref)
extract<int&>(^^x)
extract<int&>(std::meta::reflect_object(c))
extract<double&>(ref)
extract<int(&)(int)>(^^f)
extract<int(*)(double)>(^^f)
extract<int(*)(int)noexcept>(^^f)
extract<int(P::*)()>(^^P::f)
extract<unsigned P::*>(^^P::b)
extract<long P::*>(^^P::x)
extract<int*>(std::meta::reflect_constant(&c))
extract<void*>(std::meta::reflect_constant(&x))
constant_of(ref)
constant_of(^^P::x)
object_of(^^f)
object_of(^^int)
object_of(std::meta::reflect_constant(1))
identifier_of(ref)
parent_of(ref)
EOF

for compiler in "$c" ${REFLECTION_CXX:+"$REFLECTION_CXX"}; do
    for source in objects members arguments; do
        for opt in -O0 -O3; do
            "$compiler" -std=c++26 -freflection -Werror "$opt" "$source.cpp" -o run
            ./run
        done
    done
    while read -r query; do
        cat >bad.cpp <<EOF
#include <meta>
struct P { int x; unsigned b:3; constexpr int f() const {return x;} };
struct Bad { mutable int x; };
struct Text { const char* s; };
constexpr int c=2;
int x=1;
constexpr int f(int x){return x+1;}
constexpr auto ref=std::meta::reflect_object(x);
constexpr decltype(auto) y=std::meta::$query;
EOF
        if "$compiler" -std=c++26 -freflection -fsyntax-only bad.cpp >err 2>&1; then
            echo "accepted invalid query $query" >&2
            exit 1
        fi
        grep -q 'error:' err || { cat err >&2; exit 1; }
    done <bad.txt
done
echo 'reflection object and pointer tests passed'
