#!/bin/sh
set -eu
c=$(realpath "$1")
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
cd "$d"

cat >common.h <<'EOF'
#include <meta>
#include <ranges>
#include <type_traits>
union U { int x; int y; };
union Nested { U sub; int n; };
union Link { unsigned long n; const int* p; };
struct Fields { int a; int b; };
union Payload { Fields fields; int data[2]; int n; };
constexpr U a{.x=3}, b{.y=3};
constexpr U x[]={{.x=3},{.y=3}}, y[]={{.y=3},{.x=3}};
template<U v> struct Key {static constexpr auto address(){return &v;}};
EOF

cat >unions.cpp <<'EOF'
#include "common.h"
constexpr auto p=std::define_static_object(a), q=std::define_static_object(b);
static_assert(p!=q&&p->x==3&&q->y==3);
static_assert(Key<a>::address()==p&&Key<b>::address()==q);
static_assert(!std::is_same_v<Key<a>,Key<b>>);
static_assert(std::meta::reflect_constant(a)!=std::meta::reflect_constant(b));
static_assert(std::meta::template_arguments_of(^^Key<a>)[0]==std::meta::reflect_constant(a));
static_assert(std::meta::substitute(^^Key,{std::meta::reflect_constant(b)})==^^Key<b>);

constexpr auto s=std::define_static_array(x);
constexpr auto rev=std::define_static_array(x|std::views::reverse);
static_assert(rev[0].y==3&&rev[1].x==3&&s[0].x==3&&s[1].y==3);
static_assert(std::meta::reflect_constant_array(x)!=std::meta::reflect_constant_array(y));
static_assert(std::meta::reflect_constant_array(x|std::views::reverse)==std::meta::reflect_constant_array(y));
constexpr U grid[][2]={{{.x=3},{.y=3}},{{.y=3},{.x=3}}};
constexpr auto matrix=std::define_static_array(grid);
static_assert(matrix[0][1].y==matrix[1][1].x);
constexpr int k=23;
constexpr Link links[]={{.n=0x1000000000000UL},{.p=&k}};
constexpr auto values=std::define_static_array(links);
static_assert(values[0].n==0x1000000000000UL&&values[1].p==&k);

struct Pair { U pair[2]; int n; };
constexpr Pair l{{{.x=3},{.y=3}},8},r{{{.y=3},{.x=3}},8};
static_assert(std::meta::reflect_constant(l)!=std::meta::reflect_constant(r));
constexpr Nested n1{.sub={.x=5}},n2{.sub={.y=5}},n3{.n=5};
static_assert(std::meta::reflect_constant(n1)!=std::meta::reflect_constant(n2));
static_assert(std::meta::reflect_constant(n3)!=std::meta::reflect_constant(n2));

union Array {U sub[2]; int n;};
consteval auto change(){
 Array z{.n=3};
 z.sub[0].x=2;
 z.sub[1].y=4;
 return std::meta::reflect_constant(z);
}
static_assert(change()==std::meta::reflect_constant(Array{.sub={{.x=2},{.y=4}}}));
consteval auto copy(){
 U z[]={{.x=3},{.y=3}};
 z[0]=z[1];
 return std::meta::reflect_constant(z[0]);
}
static_assert(copy()==std::meta::reflect_constant(b));
consteval auto indexed(){
 Nested data[257]{};
 for(int i=256;i>=0;--i) data[i].sub.y=i;
 data[113].sub=data[17].sub;
 data[17].n=8;
 return std::define_static_array(data);
}
constexpr auto indexed_data=indexed();
static_assert(indexed_data[113].sub.y==17&&indexed_data[17].n==8&&indexed_data[256].sub.y==256);
consteval U make(int n){U item{.x=n};item.y=n+1;return item;}
constexpr auto made=make(2);
static_assert(made.y==3);
union WithConstructor{int n;int m;constexpr WithConstructor(bool first){if(first)n=7;else m=7;}};
static_assert(std::meta::reflect_constant(WithConstructor(true))!=std::meta::reflect_constant(WithConstructor(false)));
union W{long a;char c;};
consteval auto smaller(){W w{.a=65537};w.c=1;return std::meta::reflect_constant(w);}
static_assert(smaller()==std::meta::reflect_constant(W{.c=1}));
consteval int rebind(){
 U t{.x=3};int* v=&t.x;*v=8;t.y=5;v=&t.y;return *v;
}
static_assert(rebind()==5);
constexpr U row[3]={{.y=3}};
constexpr U expanded[]={{.y=3},{.x=0},{.x=0}};
static_assert(row[2].x==0);
static_assert(std::meta::reflect_constant_array(row)==std::meta::reflect_constant_array(expanded));
consteval int fill(){
 U local[2]={{.y=3}};
 Payload v{.n=8};v.fields.b=2;v.fields.a=4;
 int n=v.fields.a+v.fields.b;
 v.data[1]=n;v.n=v.data[1];return v.n+local[1].x;
}
static_assert(fill()==6);
union Bit {unsigned a;unsigned b:3;};
consteval auto bits(){Bit w{.a=0xffffu};w.b=3;return std::meta::reflect_constant(w);}
static_assert(bits()==std::meta::reflect_constant(Bit{.b=3}));
int main(){return s[0].x!=3||rev[1].x!=3||matrix[1][0].y!=3||*values[1].p!=23||p==q;}
EOF

cat >invalid.txt <<'EOF'
constexpr int n=a.y;
constexpr auto z=std::define_static_array(x); constexpr int n=z[1].x;
consteval int f(){U u{.x=3};u.y=5;return u.x;} constexpr int n=f();
consteval int f(){Nested v{.sub={.x=2}};v.n=8;v.sub.y=4;return v.sub.x;} constexpr int n=f();
consteval int f(){U u{.x=3};int* v=&u.x;u.y=5;return *v;} constexpr int n=f();
consteval int f(){U u{.x=3};int& v=u.x;u.y=5;return v;} constexpr int n=f();
constexpr int touch(U& q,int& r){q.y=7;return r;} consteval int f(){U q{.x=3};return touch(q,q.x);} constexpr int n=f();
struct X{const int a;int b;}; union Y{X x;int i;}; consteval int f(){Y v{.i=2};v.x.b=5;return v.x.b;} constexpr int n=f();
consteval int f(){Payload v{.n=2};v.fields.b=5;return v.fields.a;} constexpr int n=f();
consteval int f(){Payload v{.n=2};v.data[1]=5;return v.data[0];} constexpr int n=f();
constexpr int read(U u){return u.y;} constexpr int n=read(a);
union B{unsigned x:4;unsigned y:4;}; constexpr B z{.y=3}; constexpr int n=z.x;
consteval auto f(){int v=7;Link t[]={{.n=4},{.p=&v}};return std::define_static_array(t);} constexpr auto bad=f();
union S{int m;int n;constexpr S(int x):n(x){} constexpr S(const S& v):m(v.n){}}; constexpr auto bad=std::define_static_object(S{3});
EOF

for compiler in "$c" ${REFLECTION_CXX:+"$REFLECTION_CXX"}; do
    for opt in -O0 -O3; do
        "$compiler" -std=c++26 -freflection -Werror "$opt" unions.cpp -o run
        ./run
    done
    while read -r source; do
        printf '#include "common.h"\n%s\n' "$source" >bad.cpp
        if "$compiler" -std=c++26 -freflection -fsyntax-only bad.cpp >err 2>&1; then
            echo "accepted invalid union constant: $source" >&2
            exit 1
        fi
        grep -q 'error:' err || { cat err >&2; exit 1; }
        if grep -q 'internal compiler error' err; then cat err >&2; exit 1; fi
    done <invalid.txt
done
echo 'active union member and structural identity tests passed'
