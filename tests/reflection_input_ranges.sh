#!/bin/sh
set -eu
c=$(realpath "$1")
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
cd "$d"

cat >ranges.cpp <<'EOF'
#include <meta>
#include <ranges>
#include <array>
#include <span>
#include <iterator>
#include <vector>
#include <type_traits>
#include <string_view>
struct Iter {
 using value_type=int;
 using difference_type=long;
 int v;
 int *count;
 constexpr int operator*()const{++*count;return v*v;}
 constexpr Iter& operator++(){++v;return *this;}
 constexpr void operator++(int){++v;}
 constexpr bool operator==(int b)const{return v==b;}
};
struct Range { int n; int* count;
 constexpr Iter begin()const{*count+=10;return {0,count};}
 constexpr int end()const{*count+=100;return n;}
};
consteval int count(int n){
 int c=0;
 auto x=std::define_static_array(Range{n,&c});
 return c*1000+x.size()*100+(n?x[n-1]:0);
}
static_assert(count(4)==114409);
static_assert(count(0)==110000);
constexpr int nums[]={2,3,4};
constexpr auto a=std::define_static_array(std::views::iota(2,5));
constexpr auto b=std::define_static_array(nums|std::views::reverse);
constexpr auto c=std::define_static_array(nums|std::views::transform([](int i){return i*2;}));
constexpr auto d=std::define_static_array(std::ranges::subrange(std::counted_iterator(nums,2),std::default_sentinel));
constexpr auto e=std::define_static_array(std::vector<bool>{true,false,true});
constexpr auto f=std::define_static_array(nums|std::views::filter([](int x){return x%2==0;}));
static_assert(a.size()==3&&a[0]==2&&a[2]==4);
static_assert(b.size()==3&&b[2]==2);
static_assert(c.size()==3&&c[2]==8);
static_assert(d.size()==2&&d[1]==3);
static_assert(e.size()==3&&e[0]&&!e[1]&&e[2]);
static_assert(f.size()==2&&f[1]==4);
constexpr auto single=std::define_static_array(std::views::single(7));
static_assert(decltype(single)::extent==1&&single[0]==7);
static_assert(std::is_same_v<decltype(a),const std::span<const int>>);
constexpr auto str=std::define_static_string(std::string_view("abc")|std::views::reverse);
static_assert(str[0]=='c'&&str[2]=='a'&&str[3]==0);
constexpr auto ir=std::meta::reflect_constant_array(std::views::iota(2,5));
static_assert(ir==std::meta::reflect_constant_array(nums));
template<const int* P> struct Key {static constexpr int first=P[0];};
static_assert(std::is_same_v<Key<a.data()>,Key<std::define_static_array(nums).data()>>);
static_assert(Key<a.data()>::first==2);
static_assert(std::meta::substitute(^^Key,{std::meta::reflect_constant(a.data())})==^^Key<a.data()>);
int main(){int sum=0; for(int x:f) sum+=x; return sum!=6 || b[1]!=3 || c[0]!=4 || d[0]!=2 || !e[2] || str[1]!='b';}
EOF

cat >objects.cpp <<'EOF'
#include <meta>
#include <ranges>
#include <array>
#include <span>
#include <vector>
#include <type_traits>
struct V{
 int n;
 constexpr explicit V(int x):n(x){}
 constexpr V(V const& o):n(o.n){}
};
struct Row { V a[2]; };
constexpr Row rows[]={{{V(4),V(6)}},{{V(3),V(5)}}};
constexpr auto s=std::define_static_array(rows);
static_assert(s.size()==2&&s[0].a[1].n==6);
constexpr V src[]={V(2),V(3)};
constexpr auto x=std::define_static_array(src);
static_assert(x.size()==2&&x[1].n==3);
constexpr auto y=std::define_static_array(std::array<V,2>{V(2),V(3)});
static_assert(x.data()==y.data());
constexpr auto z=std::define_static_array(std::span<const V>{src});
static_assert(z.data()==x.data());
consteval auto local(int a){ V v[]={V(a),V(a+1)};return std::define_static_array(v); }
static_assert(local(2).data()==x.data());
static_assert(local(3).data()!=x.data());
template<const V* P> struct Key {static constexpr int pick=P[1].n;};
static_assert(std::is_same_v<Key<x.data()>,Key<y.data()>>);
static_assert(Key<x.data()>::pick==3);
static_assert(std::meta::template_arguments_of(^^Key<x.data()>)[0]==std::meta::reflect_constant(y.data()));
static_assert(std::meta::substitute(^^Key,{std::meta::reflect_constant(x.data())})==^^Key<y.data()>);
struct Cell{int n;constexpr explicit Cell(int v):n(v){}};
constexpr auto ptr=std::define_static_object(Cell{8});
template<Cell X> struct Object {static constexpr auto address(){return &X;}};
static_assert(ptr==Object<Cell{8}>::address());
static_assert(ptr!=Object<Cell{9}>::address());
static_assert(std::meta::template_arguments_of(^^Object<Cell{8}>)[0]==std::meta::reflect_constant(Cell{8}));
struct Link{const int* p; constexpr Link(const int* q):p(q){} constexpr Link(const Link& x):p(x.p){}};
constexpr int left=3,right=3;
constexpr Link links[]={{&left},{&right}};
constexpr Link reverse_links[]={{&right},{&left}};
static_assert(std::meta::reflect_constant_array(links)!=std::meta::reflect_constant_array(reverse_links));
static_assert(std::meta::reflect_constant_array(links|std::views::reverse)==std::meta::reflect_constant_array(reverse_links));
constexpr V grid[][2]={{V(1),V(2)},{V(3),V(4)}};
constexpr auto matrix=std::define_static_array(grid);
static_assert(matrix[1][0].n==3);
consteval auto vec(int n){
 std::vector<V> data;
 for(int i=0;i<n;i++)data.emplace_back(i);
 return std::define_static_array(data);
}
static_assert(vec(3)[1].n==1);
namespace sample{
struct R {};
constexpr auto begin(R const&){return src;}
constexpr auto end(R const&){return src+2;}
}
static_assert(std::define_static_array(sample::R{}).data()==x.data());
constexpr auto init=std::define_static_array(std::initializer_list<V>{V(2),V(3)});
static_assert(init.data()==x.data());
int main(){return matrix[1][1].n!=4 || vec(4)[3].n!=3 || s[1].a[1].n!=5 || local(7)[1].n!=8 || x[0].n!=2 || ptr->n!=8;}
EOF

cat >queries.cpp <<'EOF'
#include <meta>
#include <array>
#include <ranges>
template<class A,class B> struct Pair{};
constexpr std::meta::info types[]={^^int, ^^double};
constexpr auto reversed=std::meta::substitute(^^Pair,types|std::views::reverse);
static_assert(reversed==^^Pair<double,int>);
consteval auto build(){
 std::meta::info local[]={^^int, ^^double};
 return std::meta::substitute(^^Pair,local|std::views::reverse);
}
static_assert(build()==^^Pair<double,int>);
int main(){return 0;}
EOF

cat >common.h <<'EOF'
#include <meta>
#include <ranges>
struct Iter {
 using value_type=int;
 using difference_type=long;
 int v;
 constexpr int operator*()const{return v;}
 constexpr Iter& operator++(){++v;return *this;}
 constexpr bool operator==(int b)const{return v==b;}
};
struct Incomplete { constexpr Iter begin() const{return {0};} constexpr int end() const{return 2;} };
struct Changed { int n; constexpr Changed(int v):n(v){} constexpr Changed(const Changed& x):n(x.n+1){} };
struct Link {
 const int* p;
 constexpr Link(const int* q):p(q){}
 constexpr Link(const Link& x):p(x.p){}
};
consteval auto dangling(int x){Link a[]={{&x}};return std::define_static_array(a);}
consteval auto expired(int i){int nums[]={i,i+1};return std::views::reverse(nums);}
constexpr int ids[]={1,2};
constexpr volatile int vol[]={1,2};
int data[]={1,2};
template<class...>struct List{};
EOF

cat >invalid.txt <<'EOF'
std::define_static_array(Incomplete{})
std::define_static_array(vol)
std::define_static_string(std::views::iota(0,4))
std::define_static_array(data|std::views::reverse)
std::define_static_array(expired(1))
std::define_static_object(Changed{1})
std::meta::substitute(^^List,ids|std::views::reverse)
dangling(5)
EOF

reject() {
    if "$compiler" -std=c++26 -freflection -fsyntax-only bad.cpp >err 2>&1; then
        echo "accepted invalid promotion $query" >&2
        exit 1
    fi
    grep -q 'error:' err || { cat err >&2; exit 1; }
    if grep -q 'internal compiler error' err; then cat err >&2; exit 1; fi
}

for compiler in "$c" ${REFLECTION_CXX:+"$REFLECTION_CXX"}; do
    for src in ranges objects queries; do
        for opt in -O0 -O3; do
            "$compiler" -std=c++26 -freflection -Werror "$opt" "$src.cpp" -o run
            ./run
        done
    done
    while read -r query; do
        printf '#include "common.h"\nconstexpr auto r=%s;\n' "$query" >bad.cpp
        reject
    done <invalid.txt
done

# [temp.arg.nontype]/4 also applies to each array element. GCC 16
# currently accepts Changed in arrays, despite rejecting a single object.
compiler="$c"
query='std::define_static_array(a)'
printf '#include "common.h"\nconstexpr Changed a[]={Changed{1}};\nconstexpr auto r=%s;\n' "$query" >bad.cpp
reject
echo 'input range and structural element promotion tests passed'
