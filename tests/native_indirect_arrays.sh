#!/bin/sh
# Itanium substitutions span array dimensions, cv-qualification and pointers.
set -eu
c=$(realpath "$1")
host=${CXX:-g++}
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
cd "$d"
export FTLC_NOCACHE=1
cat >api.h <<'CPP'
struct Record { int x; };
void touch(int (&)[3], int (&)[3], int (*)[2], int*&, int*&, Record (&)[3][2], Record (*)[2]);
int read(const int (&)[3], const int (*)[2], const Record (&)[2], int* const&, int**);
CPP
cat >api.cpp <<'CPP'
#include "api.h"
void touch(int (&a)[3], int (&b)[3], int (*m)[2], int*& p, int*& q, Record (&x)[3][2], Record (*z)[2]) {
    a[1]++; b[2]+=2; m[1][0]=8; *p+=5; q=p; x[1][1].x+=2; z[2][1].x=9;
}
int read(const int (&a)[3], const int (*m)[2], const Record (&q)[2], int* const &p, int** w) {
    return a[0]+m[0][0]+q[1].x+*p+**w;
}
CPP
cat >main.cpp <<'CPP'
#include "api.h"
int main() {
    int a[3]={4},b[3]={},m[2][2]={{6}};
    Record x[3][2]={};
    int *p=&a[0], *q=nullptr;
    touch(a,b,m,p,q,x,x);
    if (q!=p || *q!=9 || a[1]!=1 || b[2]!=2 || m[1][0]!=8 || x[1][1].x!=2 || x[2][1].x!=9) return 1;
    return read(a,m,x[1],p,&q)!=35;
}
CPP
for opt in -O0 -O3; do
    for unit in api main; do
        "$host" -std=c++23 "$opt" -c "$unit.cpp" -o "$unit.g.o"
        "$c" --native-link -fnative-cxx -std=c++23 "$opt" -c "$unit.cpp" -o "$unit.f.o"
    done
    for t in f g; do nm -g --defined-only -P "api.$t.o" | awk '$2=="T"{print $1}' | sort >"$t.nm"; done
    cmp g.nm f.nm
    test "$(wc -l <g.nm)" -eq 2
    "$host" main.g.o api.f.o -o run
    ./run
    "$host" main.f.o api.g.o -o run
    ./run
done
cat >bad.cpp <<'CPP'
struct Bitfield { int a:3; };
int bad(Bitfield (&v)[3]) { return v[0].a; }
CPP
if "$c" --native-link -fnative-cxx -c bad.cpp -o bad.o >err 2>&1; then exit 1; fi
grep -q 'unsupported exported C++ definition' err
