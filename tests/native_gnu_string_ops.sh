#!/bin/sh
# Exercise the GNU string subset across a real libstdc++ boundary.
set -eu
c=$(realpath "$1")
host=${CXX:-g++}
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
cd "$d"
cat >api.cpp <<'EOF'
#include <string>
#include <string_view>
using S=std::string;
using V=std::string_view;
using N=unsigned long;
namespace ops {
int cmp(const S& a,const S& b) {
    V v(b);
    return (a==b) | ((a!=b)<<1) | ((a<b)<<2) | ((a>b)<<3) | ((a<=b)<<4) | ((a>=b)<<5)
        | ((v==a)<<6) | ((v!=a)<<7) | ((v<a)<<8) | ((v>a)<<9) | ((v<=a)<<10) | ((v>=a)<<11)
        | ((a==v)<<12) | ((a!=v)<<13) | ((a<v)<<14) | ((a>v)<<15) | ((a<=v)<<16) | ((a>=v)<<17)
        | (((a<=>b)<0)<<18);
}
int lit(const S& a) {
    return (a=="abc") | ((a!="abc")<<1) | ((a<"abc")<<2) | ((a>"abc")<<3) | ((a<="abc")<<4) | ((a>="abc")<<5)
        | (("abc"==a)<<6) | (("abc"!=a)<<7) | (("abc"<a)<<8) | (("abc">a)<<9) | (("abc"<=a)<<10) | (("abc">=a)<<11);
}
S concat(const S& a, const S& b) { return '<'+a+":"+b+'>'; }
S mixed(const S& a, long long v) {return ("prefix"+a.substr(1)+std::to_string(v)).append(a,0,2);}
S plain(const S& a,const S& b) {return a+b;}
S extra(S a) {a.append(3,'q');a.append(a,1); return a;}
S write(S a) {a.assign(2,'j'); a.at(0)='a'; a.back()='b'; return a;}
char read(const S& a,N pos) {return a.at(pos);}
S part(const S& a,N pos,N count) {return a.substr(pos,count);}
void search(const S& a, const S& b, N pos, N* out) {
    out[0]=a.find(b,pos);
    out[1]=a.rfind(b,pos);
    out[2]=a.find(b.data(),pos,b.size());
    out[3]=a.rfind(b.data(),pos,b.size());
    out[4]=a.find(b.c_str(),pos);
    out[5]=a.rfind(b.c_str(),pos);
    out[6]=a.find('\0',pos);
    out[7]=a.rfind('\0',pos);
    out[8]=a.find(V(b),pos);
    out[9]=a.rfind(V(b),pos);
}
S number(long long i) {return std::to_string(i);}
S unumber(unsigned long long i) {return std::to_string(i);}
S formats(int i,unsigned u,long x,unsigned long y) {
    return std::to_string(i)+","+std::to_string(u)+","+std::to_string(x)+","+std::to_string(y);
}
}
EOF
cat >host.cpp <<'EOF'
#include <new>
#include <cstdlib>
static long live, allocations;
void* operator new(std::size_t n) {
    void* p=std::malloc(n?n:1);
    if(!p) throw std::bad_alloc();
    ++allocations; ++live;
    return p;
}
void operator delete(void* p) noexcept { if(p){ --live; std::free(p); } }
void operator delete(void* p,std::size_t) noexcept { ::operator delete(p); }
#include <string>
#include <climits>
#include <cassert>
#include <cstdio>
using S=std::string;
using N=unsigned long;
namespace ops {
int cmp(const S&,const S&);
int lit(const S&);
S concat(const S&,const S&);
S mixed(const S&,long long);
S plain(const S&,const S&);
S extra(S);
S write(S);
char read(const S&,N);
S part(const S&,N,N);
void search(const S&,const S&,N,N*);
S number(long long);
S unumber(unsigned long long);
S formats(int,unsigned,long,unsigned long);
}
int bits(const S& a,const S& b) {
    return (a==b) | ((a!=b)<<1) | ((a<b)<<2) | ((a>b)<<3) | ((a<=b)<<4) | ((a>=b)<<5);
}
void run() {
    for (long long n: {LLONG_MIN, -999LL, -1LL, 0LL, 1LL, 1234567LL, LLONG_MAX}) {
        assert(ops::number(n)==std::to_string(n));
        assert(ops::unumber((unsigned long long)n)==std::to_string((unsigned long long)n));
    }
    assert(ops::formats(INT_MIN,UINT_MAX,LONG_MIN,ULONG_MAX)=="-2147483648,4294967295,-9223372036854775808,18446744073709551615");
    const S samples[] = {"","abc", "z", S("a\0b",3), S(1,char(255)), S(15,'x'), S(16,'x'), S(127,'x')};
    for (const S& a:samples) {
        assert(ops::lit(a)==(bits(a,"abc")|(bits("abc",a)<<6)));
        assert(ops::write(a)=="ab");
        S expected=a+"qqq";
        assert(ops::extra(a)==expected+expected.substr(1));
        assert(ops::part(a,a.size(),S::npos).empty());
        assert(ops::part(a,0,a.size()+10)==a);
        if (!a.empty()) {
            assert(ops::mixed(a,LLONG_MIN)=="prefix"+a.substr(1)+std::to_string(LLONG_MIN)+a.substr(0,2));
            assert(ops::read(a,0)==a.front());
        }
        for (const S& b:samples) {
            int mask=bits(a,b)|(bits(b,a)<<6)|(bits(a,b)<<12)|((a<b)<<18);
            assert(ops::cmp(a,b)==mask);
            assert(ops::concat(a,b)=='<'+a+":"+b+'>');
            assert(ops::plain(a,b)==a+b);
            for (N pos:{0UL,1UL,a.size(),a.size()+1,S::npos}) {
                N wanted[]={a.find(b,pos),a.rfind(b,pos),a.find(b,pos),a.rfind(b,pos),a.find(b.c_str(),pos),a.rfind(b.c_str(),pos),a.find('\0',pos),a.rfind('\0',pos),a.find(b,pos),a.rfind(b,pos)};
                N found[10];
                ops::search(a,b,pos,found);
                for (int i=0;i<10;++i) assert(found[i]==wanted[i]);
            }
        }
    }
    puts("GNU string operations passed");
}
int main() {
    long baseline=live;
    run();
    assert(live==baseline && allocations>0);
}
EOF
cat >bounds.cpp <<'EOF'
#include <string>
#include <cstdlib>
#include <stdexcept>
#include <exception>
namespace ops {
std::string part(const std::string&, unsigned long, unsigned long);
char read(const std::string&, unsigned long);
}
int main(int argc,char**) {
    // No handler crosses an FTLC frame. Verify the uncaught host exception.
    std::set_terminate([] {
        auto p=std::current_exception();
        if (!p) std::_Exit(2);
        try { std::rethrow_exception(p); }
        catch (const std::out_of_range&) { std::_Exit(0); }
        catch (...) { std::_Exit(3); }
    });
    if (argc==1) (void)ops::part("abc",4,1);
    else (void)ops::read("abc",3);
    return 1;
}
EOF
"$host" -std=c++23 -O2 -c host.cpp -o host.o
"$host" -std=c++23 -O2 -c bounds.cpp -o bounds.o
for mode in host -O0 -O3; do
    if [ "$mode" = host ]; then
        "$host" -std=c++23 -O2 -c api.cpp -o api.o
    else
        "$c" --native-link -fnative-cxx -fgnu-string-abi -std=c++23 "$mode" -c api.cpp -o api.o
    fi
    "$host" host.o api.o -o run
    ./run
    "$host" bounds.o api.o -o bounds
    ./bounds
    ./bounds at
done
