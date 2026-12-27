#!/bin/sh
# Check C++11 ABI tags, invisible references and caller-owned temporaries.
set -eu
c=$(realpath "$1")
host=${CXX:-g++}
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
cd "$d"
cat >api.cpp <<'EOF'
#include <string>
#include <utility>
using S=std::string;
struct Named {S s; unsigned long v;};
namespace text {
void observe(const S&);
void host_consume(S);
S host_return(S);
void consume(S s) {observe(s);}
void delegate(const S& s) {host_consume(s);}
S origin(const char* p, unsigned long n){ return S(p,n); }
S literal(){return "xyz";}
S identity(S s) {return s;}
S edit(S s) {s.push_back('x');return s;}
S forward(const S& s) { return host_return(s); }
S pair(S s,S b){ s.append(b); return s; }
Named tagged(Named n){n.s.push_back('y'); n.v+=n.s.size();return n;}
unsigned long seventh(long a,long b,long c,long d,long e,long f,S s,long z) {
    observe(s);
    return a+b+c+d+e+f+s.size()+z;
}
}
EOF
cat >host.cpp <<'EOF'
#include <string>
#include <new>
#include <cstdlib>
#include <cstdio>
#include <cassert>
#include <utility>
using S=std::string;
struct Named {S s; unsigned long v;};
static const void* observed;
static const void* buffer;
static int dtors, frees, observed_calls, live;
static bool counting;
void* operator new(std::size_t n) {
    void* p=std::malloc(n?n:1);
    if (!p) throw std::bad_alloc();
    ++live;
    return p;
}
void operator delete(void* p) noexcept {
    if (p) {
        if (counting && p==buffer) ++frees;
        --live;
        std::free(p);
    }
}
void operator delete(void* p, std::size_t) noexcept { ::operator delete(p); }
extern "C" void real_dtor(void*) asm("__real__ZNSt7__cxx1112basic_stringIcSt11char_traitsIcESaIcEED1Ev");
extern "C" void wrap_dtor(void*) asm("__wrap__ZNSt7__cxx1112basic_stringIcSt11char_traitsIcESaIcEED1Ev");
extern "C" void wrap_dtor(void* p) {
    if (counting && observed==p) ++dtors;
    real_dtor(p);
}
namespace text {
void consume(S);
void delegate(const S&);
S origin(const char*, unsigned long);
S literal();
S identity(S);
S edit(S);
S forward(const S&);
S pair(S,S);
Named tagged(Named);
unsigned long seventh(long,long,long,long,long,long,S,long);
static const S* original;
static void check(const S& s) {
    assert(s==*original && s.data()[s.size()]==0);
    assert(s.capacity()>=s.size());
    assert((s.data()==reinterpret_cast<const char*>(&s)+16)==(s.size()<=15));
}
void observe(const S& s) {
    check(s);
    assert(s.data()!=original->data());
    observed=&s;
    buffer=s.data();
    ++observed_calls;
}
void host_consume(S s) {observe(s);}
S host_return(S s) {observe(s); return s;}
}
int main() {
    for (unsigned n: {0,1,14,15,16,17,31,4096}) {
        int before=live;
        {
            S src(n,'k');
            if (n>3) src[2]=0;
            text::original=&src;
            for (int mode: {0,1,2}) {
                int baseline=live;
                observed=buffer=nullptr;
                dtors=frees=observed_calls=0;
                counting=true;
                if (mode==0) text::consume(src);
                else if (mode==1) text::delegate(src);
                else assert(text::seventh(1,2,3,4,5,6,src,7)==28+n);
                counting=false;
                assert(observed_calls==1 && live==baseline);
                assert(frees==(n>15));
                // Only FTLC imports the complete-object destructor via --wrap.
                assert(dtors==(mode==1));
            }
            text::check(text::origin(src.data(),src.size()));
            assert(text::literal()=="xyz");
            text::check(text::identity(src));
            text::check(text::forward(src));
            assert(text::edit(src)==src+"x");
            assert(text::pair(src,src)==src+src);
            Named a{src,42};
            Named b=text::tagged(a);
            assert(a.s==src && b.s==src+"y" && b.v==43+n);
            S tmp=src;
            const char* p=tmp.data();
            S result=text::identity(std::move(tmp));
            text::check(result);
            if (n>15) assert(result.data()==p);
        }
        assert(live==before);
    }
    puts("GNU string value ownership passed");
}
EOF
"$host" -std=c++23 -O2 -c host.cpp -o host.o
"$host" -std=c++23 -O2 -c api.cpp -o g.o
nm -g -P --defined-only g.o | awk '$2=="T"{print $1}' | sort >g.nm
for opt in -O0 -O3; do
    "$c" --native-link -fnative-cxx -fgnu-string-abi -std=c++23 "$opt" -c api.cpp -o f.o
    nm -g -P --defined-only f.o | awk '$2=="T"{print $1}' | sort >f.nm
    diff -u g.nm f.nm
    "$host" host.o f.o -Wl,--wrap=_ZNSt7__cxx1112basic_stringIcSt11char_traitsIcESaIcEED1Ev -o run
    ./run
done
cat >bad.cpp <<'EOF'
#include <string>
extern "C" unsigned long size(std::string v) {return v.size();}
EOF
if "$c" --native-link -fnative-cxx -fgnu-string-abi -c bad.cpp -o bad.o 2>err; then exit 1; fi
grep -q 'unsupported C ABI signature' err
