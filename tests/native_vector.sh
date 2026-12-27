#!/bin/sh
# libstdc++ owns the storage even when caller and callee use different compilers.
set -eu
c=$(realpath "$1")
host=${CXX:-g++}
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
cd "$d"
cat >api.h <<'EOF'
#include <vector>
namespace samples {
using Row = std::vector<double>;
struct Table { Row alpha; Row beta; };
Table add(const Table&, const Table&);
Row grow(Row, double);
Row relay(Row&&);
void append(Row&,double);
Row make(int);
}
EOF
cat >lib.cpp <<'EOF'
#include "api.h"
namespace samples {
Table add(const Table& a,const Table& b) {
    Table t{a.alpha,Row(a.beta.size())};
    for(unsigned long i=0;i<t.beta.size();++i)t.beta[i]=a.beta[i]+b.beta[i];
    return t;
}
Row grow(Row a,double x){a.push_back(x);return a;}
Row relay(Row&& a){return static_cast<Row&&>(a);}
void append(Row& a,double x){a.push_back(x);}
Row make(int n){return Row(n,2.0);}
}
EOF
cat >client.cpp <<'EOF'
#include "api.h"
#include <optional>
// A runtime template can request a user class's implicit destructor first.
inline std::optional<samples::Table> sample() { samples::Table t; return t; }
extern "C" int live();
extern "C" int total();
extern "C" int owns(const void*,unsigned long);
int exercise(){
    using namespace samples;
    Table a{{1,2},{3,4}},b{{2,3},{-1,4}};
    Table c=add(a,b);
    if(c.alpha.size()!=2 || c.beta.size()!=2 || c.beta[0]!=2 || c.beta[1]!=8 || c.alpha.data()==a.alpha.data())return 1;
    Row d=make(5);
    if(d.size()!=5 || d[4]!=2 || !owns(d.data(),d.capacity()*sizeof(double)))return 2;
    append(d,7);
    if(d.size()!=6 || d[5]!=7)return 3;
    auto e=grow(d,8);
    if(d.size()!=6 || e.size()!=7 || e[6]!=8 || e.data()==d.data())return 4;
    auto f=grow(static_cast<Row&&>(e),9);
    if(!e.empty() || f.size()!=8 || f[7]!=9)return 5;
    double* p=f.data();
    auto g=relay(static_cast<Row&&>(f));
    if(!f.empty() || g.data()!=p || !owns(p,g.capacity()*sizeof(double)))return 6;
    d=g;
    if(d.data()==p || d.size()!=8 || d[6]!=8)return 7;
    d=static_cast<Row&&>(g);
    if(!g.empty() || d.data()!=p || d[7]!=9)return 8;
    return 0;
}
int main(){
    int before=live(), n=total();
    int result=exercise();
    if(result)return result;
    if(total()==n || live()!=before)return 9;
    return 0;
}
EOF
cat >track.cpp <<'EOF'
#include <cstdlib>
#include <new>
struct Block {void* p; unsigned long bytes;};
static Block blocks[128];
static int used, calls;
extern "C" int live() {return used;}
extern "C" int total() {return calls;}
extern "C" int owns(const void* p,unsigned long bytes) {
    for(int i=0;i<used;i++)if(blocks[i].p==p)return bytes==blocks[i].bytes;
    return 0;
}
void* operator new(unsigned long bytes) {
    if(used==128)std::abort();
    void* p=std::malloc(bytes?bytes:1);
    if(!p)throw std::bad_alloc();
    blocks[used++]={p,bytes};
    ++calls;
    return p;
}
void operator delete(void* p) noexcept {
    if(!p)return;
    for(int i=0;i<used;i++)if(blocks[i].p==p){
        blocks[i]=blocks[--used];
        std::free(p);
        return;
    }
    std::abort();
}
void operator delete(void* p,unsigned long bytes) noexcept {
    if(p&&!owns(p,bytes))std::abort();
    ::operator delete(p);
}
EOF
cat >throws.cpp <<'EOF'
#include "api.h"
double checked(const samples::Row& a, unsigned long i){return a.at(i);}
void force_length(samples::Row& a){a.reserve(a.max_size()+1);}
EOF
cat >catch.cpp <<'EOF'
#include "api.h"
#include <stdexcept>
double checked(const samples::Row&, unsigned long);
void force_length(samples::Row&);
int main(){
    samples::Row a{1,2,3};
    if (checked(a,2)!=3) return 1;
    try { checked(a,3); return 2; } catch(const std::out_of_range&) {}
    try { force_length(a); return 3; } catch(const std::length_error&) {}
    return a.size()!=3 || a[2]!=3;
}
EOF
ft() { "$c" --native-link -fnative-cxx -fgnu-vector-abi -std=c++23 "$@"; }
"$host" -std=c++20 -c track.cpp -o track.o
for opt in -O0 -O3; do
    for f in lib client; do
        ft -fPIC "$opt" -c "$f.cpp" -o "$f.f.o"
        "$host" -std=c++23 -fPIC "$opt" -c "$f.cpp" -o "$f.g.o"
    done
    for i in f g; do
        nm -g --defined-only lib.$i.o | awk '$2=="T"{print $3}' | sort >symbols.$i
        "$host" -shared -Wl,-z,text,--fatal-warnings lib.$i.o -o librows.so
        for j in f g; do
            "$host" -rdynamic client.$j.o track.o -L. -lrows '-Wl,-rpath,$ORIGIN' -o run
            ./run
        done
    done
    cmp symbols.f symbols.g
    ft "$opt" -c throws.cpp -o throws.o
    "$host" -std=c++23 "$opt" catch.cpp throws.o -o run
    ./run
done
cat >api.cpp <<'EOF'
export module rows;
export int count() { return 1; }
EOF
echo 'import rows;
int main() { return count()!=1; }' >use.cpp
ft -fmodules -c api.cpp -o api.o
"$c" --native-link -std=c++23 -fmodules -c use.cpp -o use.o
if "$c" --native-link -std=c++23 -fmodules -fno-gnu-vector-abi -c use.cpp -o use.o 2>err; then exit 1; fi
grep -q 'incompatible module interface' err
for type in 'std::vector<bool>' 'std::vector<std::vector<double>>' 'std::vector<double,Custom>'; do
    printf '#include <vector>\nstruct Custom {};\nvoid bad(%s&) {}\n' "$type" >bad.cpp
    if ft -c bad.cpp -o bad.o 2>err; then exit 1; fi
    grep -Eq 'unsupported exported C[+][+] definition|unsupported.*parameter|no type named' err
done
if "$c" --native-link -fnative-cxx -std=c++23 -c lib.cpp -o bad.o 2>err; then exit 1; fi
grep -q 'unsupported exported C++ definition' err
echo 'native vector tests passed'
