#!/bin/sh
# Compare C++11 libstdc++ names, storage and lifetime in both directions.
set -eu
c=$(realpath "$1")
host=${CXX:-g++}
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
cd "$d"

cat >api.cpp <<'EOF'
#include <string>
#include <utility>
#include <type_traits>
#include <cstddef>
using S=std::string;
static_assert(std::is_same_v<S,std::basic_string<char>>);
static_assert(std::is_same_v<S,std::basic_string<char,std::char_traits<char>,std::allocator<char>>>);
static_assert(sizeof(S)==32 && alignof(S)==8);
static_assert(!std::is_trivially_copyable_v<S> && std::is_nothrow_move_constructible_v<S>);
using Other = std::basic_string<char, std::char_traits<char>, std::allocator<int>>;
static_assert(!std::is_same_v<S, Other>);
struct Named {S s; unsigned long v;};
static_assert(offsetof(Named,v)==32 && sizeof(Named)==40);
namespace demo {
S* get();
S* forward_get() { return get(); }
unsigned long inspect(const S& s){ return s.size()+s.capacity()+s.data()[s.size()]; }
const S* addr(const S& s){ return &s; }
void copy(S& dst, const S& src) {dst = src;}
void move(S& dst, S&& src) {dst = std::move(src);}
void swap_pair(S& a,S& b){a.swap(b);}
void reserve(S& s, unsigned long n) {s.reserve(n);}
void shrink(S& s){s.shrink_to_fit();}
void append(S& s,const char* p,unsigned long n) {s.append(p,n);}
void mutate(S& s) {s.clear();s.assign("abc");s+="ok";s.push_back('!');s.resize(19,'_');}
void repeated(S& s,unsigned long n){ S a(n,'x'); s = std::move(a); }
bool visit(S& s);
bool make(S& dst,const char* p,unsigned long n) {
 S a(p,n); if (!visit(a)) return false;
 S b(a); S c(std::move(b));
 if (!b.empty() || b.data()[0] || b.capacity()<15) return false;
 if (c.size()!=a.size() || c.data()==a.data()) return false;
 dst=std::move(c); return c.empty() && !c.data()[0];
}
bool named(Named* p) {p->s.append("y"); p->v+=p->s.size();return p->s.data()[p->s.size()]==0;}
}
EOF
cat >host.cpp <<'EOF'
#include <string>
#include <utility>
#include <cstdlib>
#include <cstring>
#include <new>
#include <cassert>
#include <cstdio>
using S=std::string;
struct Named { S s; unsigned long v; };
static long live, allocations;
void* operator new(std::size_t n) {
    void* p=std::malloc(n?n:1);
    if(!p) throw std::bad_alloc();
    ++allocations; ++live;
    return p;
}
void operator delete(void* p) noexcept { if(p){ --live; std::free(p); } }
void operator delete(void* p,std::size_t) noexcept { ::operator delete(p); }
namespace demo {
S* get() {return nullptr;}
S* forward_get();
unsigned long inspect(const S&);
const S* addr(const S&);
void copy(S&,const S&);
void move(S&,S&&);
void swap_pair(S&,S&);
void reserve(S&,unsigned long);
void shrink(S&);
void append(S&,const char*,unsigned long);
void mutate(S&);
void repeated(S&,unsigned long);
bool make(S&,const char*,unsigned long);
bool named(Named*);
static const S* expected;
bool visit(S& s){
   assert(s==*expected && s.capacity()==expected->capacity() && s.data()[s.size()]==0);
   assert((s.data()==reinterpret_cast<const char*>(&s)+16)==(s.size()<=15));
   s.push_back('v');
   return true;
}
}
int main(){
  assert(demo::forward_get()==nullptr);
  for(unsigned n: {0,1,14,15,16,17,23,24,127,8192}){
    long before=live;
    {
      S src(n,'x');
      if(n>3) src[2]=0;
      demo::expected=&src;
      S s;
      assert(demo::make(s,src.data(),n) && s==src+"v");
      assert(demo::addr(s)==&s && demo::inspect(s)==s.size()+s.capacity());
      S t;
      demo::copy(t,s); assert(t==s && t.data()!=s.data());
      demo::move(t,std::move(s)); assert(t==src+"v" && s.empty());
      demo::swap_pair(s,t); assert(t.empty() && s==src+"v");
      demo::reserve(s,333); assert(s.capacity()>=333 && demo::inspect(s)==s.size()+s.capacity());
      demo::append(s,s.data(),s.size());
      assert(s==(src+"v")+(src+"v"));
      demo::mutate(t); assert(t=="abcok!"+S(13,'_'));
      t.resize(4); demo::shrink(t); assert(t=="abco" && t.capacity()==15);
      demo::repeated(s,n); assert(s==S(n,'x'));
      Named r{src,42};
      assert(demo::named(&r) && r.s==src+"y" && r.v==43+n);
    }
    assert(live==before);
  }
  assert(allocations>0);
  printf("allocations=%ld live=%ld\n",allocations,live);
}
EOF
"$host" -std=c++23 -O2 -c host.cpp -o host.o
"$host" -std=c++23 -O2 -c api.cpp -o g.o
nm -g -P --defined-only g.o | awk '$2=="T"{print $1}' | sort >g.nm
for opt in -O0 -O3; do
    "$c" --native-link -fnative-cxx -fgnu-string-abi -std=c++23 "$opt" -c api.cpp -o f.o
    nm -g -P --defined-only f.o | awk '$2=="T"{print $1}' | sort >f.nm
    diff -u g.nm f.nm
    "$host" host.o f.o -o run
    ./run
done

cat >check.cpp <<'EOF'
#include <string>
int main() {
    std::string s("hello");
    s.reserve(48);
    return !(s.capacity()>=48 && s.size()==5 && s[0]=='h');
}
EOF
"$c" --native-link -fgnu-string-abi -std=c++23 check.cpp -o check
./check
"$c" --native-link -fgnu-string-abi -std=c++23 -shared -Wl,-z,defs,-z,text check.cpp -o check.so

cat >by_value.cpp <<'EOF'
#include <string>
struct Custom { std::string s; ~Custom() {} };
void reject(Custom) {}
EOF
if "$c" --native-link -fnative-cxx -fgnu-string-abi -c by_value.cpp -o bad.o 2>err; then exit 1; fi
grep -q "unsupported exported C++ definition 'reject'" err
echo 'export module text; export int f(){return 1;}' >text.cpp
echo 'import text; int main(){return f()!=1;}' >import.cpp
"$c" --native-link -fmodules -fgnu-string-abi -c text.cpp -o text.o
"$c" --native-link -fmodules -fgnu-string-abi -c import.cpp -o import.o
"$c" --native-link -fmodules -c import.cpp -o import-default.o
if "$c" --native-link -fmodules -fno-gnu-string-abi -c import.cpp -o bad.o 2>err; then exit 1; fi
grep -q 'incompatible module interface' err
cat >default.cpp <<'EOF'
#include <string>
static_assert(sizeof(std::string)==24);
EOF
"$c" -fsyntax-only default.cpp
if "$c" -fgnu-string-abi -fsyntax-only default.cpp 2>err; then exit 1; fi
grep -q 'static assertion' err
sed 's/==24/==32/' default.cpp >gnu.cpp
"$c" -fgnu-string-abi -fsyntax-only gnu.cpp
echo 'native GNU string tests passed'
