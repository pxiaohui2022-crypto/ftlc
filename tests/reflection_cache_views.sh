#!/bin/sh
set -eu
c=$(realpath "$1")
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
cd "$d"

cat >cache.cpp <<'EOF'
#include <meta>
#include <ranges>
#include <span>
#include <vector>
#include <type_traits>
constexpr int nums[]={1,2,3};
using A=decltype(nums|std::views::as_input);
using C=decltype(nums|std::views::cache_latest);
static_assert(std::ranges::input_range<A> && !std::ranges::common_range<A> && !std::ranges::forward_range<A>);
static_assert(std::ranges::input_range<C> && !std::ranges::common_range<C> && !std::ranges::forward_range<C>);
static_assert(!std::is_copy_constructible_v<std::ranges::iterator_t<A>>);
static_assert(!std::is_copy_constructible_v<std::ranges::iterator_t<C>>);
static_assert(std::ranges::borrowed_range<A> && !std::ranges::borrowed_range<C>);
constexpr auto a=std::define_static_array(nums|std::views::as_input);
constexpr auto c=std::define_static_array(nums|std::views::cache_latest);
static_assert(a.size()==3&&a[0]==1&&a[2]==3&&a.data()==c.data());
constexpr int runs(){
 int n=0;
 auto t=nums|std::views::transform([&](int x){++n;return x*x;})|std::views::cache_latest;
 auto i=t.begin();
 if(*i!=1||*i!=1||n!=1)return 1;
 ++i;
 if(*i!=4||*i!=4||n!=2)return 2;
 return 0;
}
static_assert(runs()==0);
int main(){return runs();}
EOF

cat >references.cpp <<'EOF'
#include <meta>
#include <ranges>
#include <vector>
#include <memory>
constexpr std::meta::info t[]={^^int,^^short};
constexpr auto vals=std::define_static_array(t|std::views::cache_latest);
static_assert(vals.size()==2&&vals[1]==^^short);
constexpr auto vec=std::define_static_array(std::vector<int>{2,3,4}|std::views::cache_latest);
static_assert(vec[1]==3);
struct X { int n; constexpr int operator&() const{return 1;} };
constexpr X x{2};
static_assert(std::addressof(x)->n==2);
constexpr bool copy(){
 int x[]={2,6};
 auto v=std::views::cache_latest(x);
 auto i=v.begin();
 if (&*i!=&x[0] || v.end()-i!=2 || i-v.end()!=-2) return false;
 *i=5;
 ++i;
 if (&*i!=&x[1] || x[0]!=5) return false;
 auto other=v;
 if (&*other.begin()!=&x[0]) return false;
 auto b=std::views::as_input(x);
 auto it=b.begin();
 if (*it!=5 || b.end()-it!=2) return false;
 ++it;
 return *it==6;
}
static_assert(copy());
int main(){return !copy();}
EOF

cat >lifetime.cpp <<'EOF'
#include <meta>
#include <ranges>
struct X {
 int *n;
 int val;
 constexpr X(int* p,int a):n(p),val(a){++*n;}
 constexpr X(X&& x):n(x.n),val(x.val){++*n;}
 constexpr ~X(){--*n;}
};
constexpr bool life(){
 int items[]={4,5};
 int live=0;
 {
  auto a=items|std::views::transform([&](int v){return X(&live,v);})|std::views::cache_latest;
  auto it=a.begin();
  if((*it).val!=4 || live!=1) return false;
  ++it;
  if(live!=0 || (*it).val!=5 || live!=1) return false;
 }
 return live==0;
}
static_assert(life());
int main(){return !life();}
EOF

cat >bad.txt <<'EOF'
void f(){int a[]={1};auto it=std::views::as_input(a).begin();auto copy=it;}
void f(){int a[]={1};auto v=std::views::cache_latest(a);auto it=v.begin();auto copy=it;}
void f(){int a[]={1};auto v=std::views::as_input(a);auto it=v.begin();--it;}
void f(){int a[]={1};auto v=std::views::cache_latest(a);auto it=v.begin();it+=1;}
EOF

for compiler in "$c" ${REFLECTION_CXX:+"$REFLECTION_CXX"}; do
    for opt in -O0 -O3; do
        for src in cache.cpp references.cpp lifetime.cpp; do
            "$compiler" -std=c++26 -freflection -Werror "$opt" "$src" -o run
            ./run
        done
    done
    while read -r source; do
        printf '#include <ranges>\n%s\n' "$source" >bad.cpp
        if "$compiler" -std=c++26 -freflection -fsyntax-only bad.cpp >err 2>&1; then
            echo "accepted invalid operation: $source" >&2
            exit 1
        fi
        grep -q 'error:' err || { cat err >&2; exit 1; }
        if grep -q 'internal compiler error' err; then cat err >&2; exit 1; fi
    done <bad.txt
done
echo 'input-only and cached reflection view tests passed'
