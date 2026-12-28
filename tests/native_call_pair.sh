#!/bin/sh
# Do not merge a call across a branch when a second register carries
# either a result word or a native exception edge.
set -eu
ulimit -c 0
c=$(realpath "$1")
cc=${CC:-gcc}
cxx=${CXX:-g++}
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
cd "$d"
export FTLC_NOCACHE=1
cat >pair.c <<'C'
struct Pair { long lo,hi; };
__attribute__((pure,noinline)) struct Pair pair(const long* p) {
    struct Pair r={*p+1,*p*5};
    return r;
}
long probe(long *p) {
    if (pair(p).lo!=4) return -1;
    return pair(p).hi;
}
int main(void) {
    long x=3;
    return probe(&x)!=15;
}
C
cat >paired.cpp <<'CPP'
#include <string>
#include <cstdlib>
struct Guard { int *value; ~Guard(){ ++*value; } };
__attribute__((noinline)) int load(int* p) { return *p; }
extern "C" int external(int);
extern "C" int call(int *p, int *count, int throw_arg) {
    Guard g{count};
    if (load(p)!=1) return 0;
    int result=load(p)+1;
    return result + external(throw_arg);
}
extern "C" int letters() {
    std::basic_string<wchar_t> s=L"ABC";
    for (int i=0; i<3; ++i) {
        if (s[i] != 65+i) std::abort();
        s[i]=97+i;
    }
    return s[1];
}
CPP
cat >host.cpp <<'CPP'
extern "C" int call(int*,int*,int);
extern "C" int letters();
extern "C" int external(int v) { if(v<0) throw 12; return v; }
int main() {
    if (letters()!=98) return 1;
    int x=1, count=0;
    if (call(&x,&count,3)!=5 || count!=1) return 2;
    try { call(&x,&count,-1); return 3; }
    catch(int i) { if(i!=12 || count!=2) return 4; }
    x=0;
    return call(&x,&count,-1)!=0 || count!=3;
}
CPP
for opt in -O0 -O2 -O3; do
    "$cc" -std=gnu17 "$opt" pair.c -o ref
    timeout 8 ./ref
    "$c" --native-object -std=gnu17 "$opt" pair.c -o pair.o
    "$cc" pair.o -o pair
    timeout 8 ./pair
    "$cxx" -std=gnu++23 "$opt" paired.cpp host.cpp -o ref
    timeout 8 ./ref
    "$c" --native-object -fnative-cxx -std=gnu++23 "$opt" paired.cpp -o paired.o
    "$cxx" -std=gnu++23 "$opt" paired.o host.cpp -o paired
    timeout 8 ./paired
done
