#!/bin/sh
set -eu
c=$(realpath "$1")
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
cd "$d"

cat >constants.cpp <<'EOF'
#include <meta>
struct Pt { int x; int y; };
struct Hold { int* p; int k; };
int g;
constexpr int f(int a){return a+2;}
consteval auto gen(int a) {return std::meta::reflect_constant(Pt{a,3});}
consteval auto val(Pt q) {return std::meta::reflect_constant(q);}
consteval auto ptr(int* p){return std::meta::reflect_constant(p);}
consteval auto hold(int* p){return std::meta::reflect_constant(Hold{p,3});}
consteval auto obj(int& i){return std::meta::reflect_object(i);}
consteval auto fun(int(&f)(int)){return std::meta::reflect_function(f);}
static_assert(gen(2)==std::meta::reflect_constant(Pt{2,3}));
static_assert(gen(2)!=gen(1));
static_assert(val({2,3})==gen(2));
static_assert(ptr(&g)==std::meta::reflect_constant(&g));
static_assert(ptr(nullptr)==std::meta::reflect_constant((int*)nullptr));
static_assert(hold(&g)==std::meta::reflect_constant(Hold{&g,3}));
static_assert(obj(g)==std::meta::reflect_object(g));
static_assert(fun(f)==^^f);
constexpr int k=6;
constexpr int twice(int x){return x*2;}
consteval auto fun_ptr(int(*p)(int)){return std::meta::reflect_constant(p);}
consteval auto byref(const int& r){return std::meta::reflect_object(r);}
consteval auto rev(Pt p) {int s=p.x;p.x=p.y;p.y=s;return std::meta::reflect_constant(p);}
consteval auto esc(int x){ auto r=gen(x); return std::meta::extract<const Pt&>(r).x; }
struct Tag { int a; const int* b; };
consteval auto tag(int x,const int* p){return std::meta::reflect_constant(Tag{x,p});}
template<Pt T> struct P{};
static_assert(std::meta::substitute(^^P,{gen(5)})==^^P<Pt{5,3}>);
static_assert(fun_ptr(f)==std::meta::reflect_constant(&f));
static_assert(fun_ptr(twice)!=fun_ptr(f));
static_assert(fun_ptr(nullptr)==std::meta::reflect_constant((int(*)(int))nullptr));
static_assert(fun(twice)==^^twice);
static_assert(std::meta::extract<int(*)(int)>(fun_ptr(f))(5)==7);
static_assert(byref(g)==std::meta::reflect_object(g));
static_assert(byref(k)==std::meta::reflect_object(k));
static_assert(rev({3,8})==gen(8));
static_assert(esc(4)==4);
static_assert(tag(4,&k)==std::meta::reflect_constant(Tag{4,&k}));
static_assert(tag(5,&k)!=tag(4,&k));
static_assert(std::meta::extract<Hold>(hold(&g)).p==&g);
int main() {
  [:obj(g):] = 4;
  auto p=std::meta::extract<int(*)(int)>(fun_ptr(twice));
  auto a=std::meta::extract<Pt>(gen(6));
  int* addr=std::meta::extract<int*>(ptr(&g));
  return p(*addr)!=8 || a.x!=6 || a.y!=3 || [:hold(&g):].p!=&g;
}
EOF

cat >invalid.txt <<'EOF'
obj(local)
hold(&local)
ptr(&local)
fun_bad(nullptr)
text("ab")
ptr((int*)1)
obj(*static_cast<int*>(nullptr))
EOF

for compiler in "$c" ${REFLECTION_CXX:+"$REFLECTION_CXX"}; do
    for opt in -O0 -O3; do
        "$compiler" -std=c++26 -freflection -Werror "$opt" constants.cpp -o run
        ./run
    done
    while read -r query; do
        cat >bad.cpp <<EOF
#include "constants.cpp"
struct S {const char* p;};
consteval auto text(const char* p){return std::meta::reflect_constant(S{p});}
consteval auto fun_bad(int(*p)(int)){return std::meta::reflect_function(*p);}
consteval auto bad(){int local=3;return $query;}
constexpr auto r=bad();
EOF
        if "$compiler" -std=c++26 -freflection -fsyntax-only bad.cpp >err 2>&1; then
            echo "accepted invalid query $query" >&2
            exit 1
        fi
        grep -q 'error:' err || { cat err >&2; exit 1; }
    done <invalid.txt
done
echo 'immediate function reflection constants passed'
