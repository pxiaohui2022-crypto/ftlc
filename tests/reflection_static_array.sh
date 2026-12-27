#!/bin/sh
set -eu
c=$(realpath "$1")
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
cd "$d"

cat >extents.cpp <<'EOF'
#include <meta>
#include <span>
#include <array>
#include <vector>
#include <string_view>
#include <type_traits>
constexpr int raw[]={1,3,5};
constexpr auto a=std::define_static_array(raw);
constexpr auto b=std::define_static_array(std::array<int,3>{1,3,5});
constexpr auto c=std::define_static_array(std::span<const int,3>{raw});
constexpr auto d=std::define_static_array(std::span<const int>{raw});
constexpr auto e=std::define_static_array(std::array<int,0>{});
constexpr auto f=std::define_static_array(std::string_view("abc"));
constexpr auto g=std::define_static_array(std::vector<int>{1,3,5});
constexpr auto h=std::define_static_array("abc");
static_assert(std::is_same_v<decltype(a),const std::span<const int,3>>);
static_assert(std::is_same_v<decltype(a),decltype(b)>);
static_assert(std::is_same_v<decltype(a),decltype(c)>);
static_assert(std::is_same_v<decltype(d),const std::span<const int>>);
static_assert(std::is_same_v<decltype(e),const std::span<const int,0>>);
static_assert(std::is_same_v<decltype(f),const std::span<const char>>);
static_assert(std::is_same_v<decltype(g),const std::span<const int>>);
static_assert(std::is_same_v<decltype(h),const std::span<const char,4>>);
static_assert(a[0]==1 && a[1]==3 && a[2]==5);
static_assert(b.size()==3 && c.size()==3 && d.size()==3);
static_assert(e.empty() && e.data()==nullptr);
static_assert(f[2]=='c' && g[1]==3);
static_assert(h[3]==0);
static_assert(a.data()!=raw);
int main(){
 int sum=0;
 for(int i:a)sum+=i;
 for(int i:g)sum+=i;
 return sum!=18 || b.data()[1]!=3 || d[2]!=5 || !e.empty() || f[0]!='a';
}
EOF

cat >immediate.cpp <<'EOF'
#include <meta>
#include <vector>
#include <string>
#include <array>
#include <span>
#include <type_traits>
consteval auto vec(int n) {
 std::vector<int> v;
 for(int i=0;i<n;i++)v.push_back(2*i+1);
 return std::define_static_array(v);
}
consteval auto raw(int n){
 int v[]={1,2,n};
 return std::define_static_array(v);
}
consteval auto str(char c){
 std::string s="ab";
 s.push_back(c);
 return std::define_static_array(s);
}
consteval auto ar(int n){
 return std::define_static_array(std::array<int,2>{n,n+1});
}
constexpr auto v=vec(5);
static_assert(v[0]==1&&v[4]==9);
static_assert(vec(0).size()==0);
static_assert(vec(0).data()==nullptr);
static_assert(raw(5).size()==3&&raw(5)[2]==5);
static_assert(str('z')[2]=='z');
static_assert(ar(3)[1]==4);
static_assert(std::is_same_v<decltype(v),const std::span<const int>>);
static_assert(std::is_same_v<decltype(raw(5)),std::span<const int,3>>);
static_assert(std::is_same_v<decltype(ar(5)),std::span<const int,2>>);
int main(){
 auto v=vec(4);
 auto r=raw(8);
 auto s=str('x');
 int n=0;
 for(auto x:v)n+=x;
 return n!=16||r[2]!=8||s[2]!='x'||ar(7)[1]!=8;
}
EOF

cat >objects.cpp <<'EOF'
#include <meta>
struct P{int x;int y;};
constexpr P data[]={{1,2},{3,4}};
constexpr auto s=std::define_static_array(data);
static_assert(s.size()==2);
static_assert(s.data()[1].x==3);
static_assert(s[1].y==4);
constexpr auto r=std::meta::reflect_constant_array(data);
static_assert(s.data()==std::meta::extract<const P*>(r));
constexpr int k=2;
constexpr const int* array[]={&k,nullptr};
constexpr auto p=std::define_static_array(array);
static_assert(p[0]==&k&&p[1]==nullptr);
int main(){
 auto t=std::define_static_array(data);
 int sum=0;
 for (auto const& v:t) sum+=v.x+v.y;
 return sum!=10 || *p[0]!=2;
}
EOF

cat >template_args.cpp <<'EOF'
#include <meta>
#include <array>
#include <type_traits>
template<const int* P> struct Key {static constexpr int first=P[0];};
template<auto& A> struct Ref {static constexpr int n=sizeof(A)/sizeof(A[0]);};
constexpr int x[]={4,5};
constexpr auto a=std::define_static_array(x);
constexpr auto b=std::define_static_array(std::array<int,2>{4,5});
constexpr auto r=std::meta::reflect_constant_array(x);
static_assert(std::is_same_v<Key<a.data()>,Key<b.data()>>);
static_assert(Key<a.data()>::first==4);
static_assert(Ref<([:r:])>::n==2);
static_assert(std::meta::substitute(^^Key,{std::meta::reflect_constant(a.data())})==^^Key<a.data()>);
static_assert(std::meta::template_arguments_of(^^Key<a.data()>)[0]==std::meta::reflect_constant(b.data()));
int main(){return Key<a.data()>::first!=4;}
EOF

cat >lifetime.cpp <<'EOF'
#include <meta>
#include <array>
#include <vector>
#include <span>
constexpr int grid[][2]={{4,2},{8,6}};
constexpr auto gs=std::define_static_array(grid);
static_assert(gs[1][1]==6);
consteval std::array<int,2> next(int& i){++i;return {i,i*2};}
consteval int once(int n){
 auto s=std::define_static_array(next(n));
 return n*10+s[1];
}
static_assert(once(4)==60);
consteval auto adapt(int x){
 int a[]={1,2,x};
 return std::define_static_array(std::span<const int>{a+1,2});
}
static_assert(adapt(5)[1]==5 && adapt(3).size()==2);
consteval auto calls(int n){
 std::vector<int> v;
 for(int i=0;i<n;i++)v.push_back(i);
 auto a=std::define_static_array(v);
 v[0]=99;
 auto b=std::define_static_array(v);
 return a[0]+b[0];
}
static_assert(calls(2)==99);
int main(){
 auto x=adapt(42);
 return gs[1][0]!=8 || *(x.begin()+1)!=42 || x.end()-x.begin()!=2;
}
EOF

cat >invalid.txt <<'EOF'
std::define_static_array(runtime)
std::define_static_array(12)
std::define_static_array(std::array<Bad,1>{Bad{1}})
std::define_static_array(std::array<const char*,1>{"text"})
std::define_static_array(values)[0]=2
std::define_static_array(std::array<int,0>{})[0]
dangling()
EOF

for compiler in "$c" ${REFLECTION_CXX:+"$REFLECTION_CXX"}; do
    for src in extents immediate objects template_args lifetime; do
        for opt in -O0 -O3; do
            "$compiler" -std=c++26 -freflection -Werror "$opt" "$src.cpp" -o run
            ./run
        done
    done
    while read -r query; do
        cat >bad.cpp <<EOF
#include <meta>
#include <array>
struct Bad {mutable int x;};
constexpr int values[]={1,2};
int runtime[]={1,2};
consteval auto dangling(){int x=3;int* p[]={&x};return std::define_static_array(p);}
constexpr auto result=$query;
EOF
        if "$compiler" -std=c++26 -freflection -fsyntax-only bad.cpp >err 2>&1; then
            echo "accepted invalid query $query" >&2
            exit 1
        fi
        grep -q 'error:' err || { cat err >&2; exit 1; }
    done <invalid.txt
done
echo 'static array span reflection tests passed'
