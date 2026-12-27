#!/bin/sh
# Usage: sh tests/native_callback.sh ./build/stage1
set -eu
c=$(realpath "$1")
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
cd "$d"
cat > api.h <<'EOF'
typedef int (*op)(int);
typedef double (*mixed)(int,double,int,double,int,double,int,double,int,double,
                        int,double,int,double,int,double,int,double);
int invoke(op, int);
typedef int (*apply)(op, int);
int run(apply, op, int);
int from_factory(op (*)(int), int);
op choose(int);
int triple(int);
int host(int);
int narrow(signed char (*)(int), int);
double many(mixed, int, double);
void put(void (*)(int*, int), int*, int);
EOF
cat > lib.c <<'EOF'
#include "api.h"
int invoke(op f, int x) { return f ? (*f)(x) : -1; }
int run(apply use,op f,int x) { return use(f,x); }
int from_factory(op (*get)(int),int x) { return get(x)(x); }
int triple(int x) { return 3*x; }
static int twice(int x) { return 2*x; }
op choose(int n) {
    if (n == 1) return twice;
    if (n == 2) return triple;
    return n == 3 ? host : 0;
}
int narrow(signed char (*f)(int), int x) { return f(x); }
double many(mixed f, int x, double y) {
    return f(x,y+1,x+2,y+3,x+4,y+5,x+6,y+7,x+8,y+9,x+10,y+11,x+12,y+13,x+14,y+15,x+16,y+17);
}
void put(void (*f)(int*, int), int* p, int x) { f(p, x); }
EOF
cat > main.c <<'EOF'
#include "api.h"
int host(int n) { return 3*n+1; }
static signed char low(int x) { return (signed char)x; }
static void set(int* p, int x) { *p = x+3; }
static double verify(int a,double b,int c,double d,int e,double f,int g,double h,int i,double j,
                     int k,double l,int m,double n,int o,double p,int q,double r) {
    return a==10 && b==21 && c==12 && d==23 && e==14 && f==25 && g==16 && h==27 && i==18 &&
           j==29 && k==20 && l==31 && m==22 && n==33 && o==24 && p==35 && q==26 && r==37 ? 3.5 : 0.;
}
int main(void) {
    if (invoke(host,10)!=31 || invoke(0,7)!=-1) return 1;
    if (run(invoke,host,3)!=10 || from_factory(choose,2)!=6) return 7;
    if (choose(0) || !choose(1) || choose(1)(7)!=14) return 2;
    if (choose(2)!=triple || choose(3)!=host || invoke(choose(2),4)!=12) return 3;
    if (many(verify,10,20.)!=3.5) return 4;
    int x=0;
    put(set,&x,28);
    if (x!=31) return 5;
    for (int i=-513; i<=513; ++i) if (narrow(low,i)!=(signed char)i) return 6;
    return 0;
}
EOF
cat > api.cpp <<'EOF'
namespace work {
using op = int (*)(int);
int call(op f,int x) { return f ? f(x) : -1; }
int inc(int x) { return x+1; }
op get() { return inc; }
}
EOF
cat > main.cpp <<'EOF'
namespace work {
using op = int (*)(int);
int call(op,int);
int inc(int);
op get();
}
int main() {
    if (work::get()!=work::inc || work::get()(4)!=5) return 1;
    if (work::call([](int x){ return 2*x; },40)!=80 || work::call(nullptr,42)!=-1) return 2;
    return 0;
}
EOF
for opt in -O0 -O3; do
    for f in main lib; do
        cc -fPIC "$opt" -c "$f.c" -o "$f.g.o"
        "$c" --native-object "$opt" -c "$f.c" -o "$f.f.o"
    done
    readelf -rW lib.f.o | grep -q 'R_X86_64_GOTPCREL .*host'
    for f in main api; do
        g++ -std=c++20 -fPIC "$opt" -c "$f.cpp" -o "$f.gxx.o"
        "$c" --native-object -fnative-cxx -std=c++20 "$opt" -c "$f.cpp" -o "$f.fxx.o"
    done
    for t in g f; do
        cc -shared -Wl,-z,text "lib.$t.o" -o libcb.so
        g++ -shared -Wl,-z,defs,-z,text "api.${t}xx.o" -o libcpp.so
        for u in g f; do
            cc "main.$u.o" -L. -lcb '-Wl,-rpath,$ORIGIN' -o run
            ./run
            g++ "main.${u}xx.o" -L. -lcpp '-Wl,-rpath,$ORIGIN' -o run
            ./run
        done
    done
done
for bad in 'int call(int (*f)(int,...)){ return f(1,2); }' \
           'int call(int (*f)(int (*)(int,...))){ return f != 0; }' \
           'struct S{int x;}; int call(struct S (*f)(int)){ return f(1).x; }' \
           'int call(int (*f)(int,...)){ return f != 0; }'; do
    echo "$bad" > bad.c
    if "$c" --native-object -c bad.c -o bad.o 2>err; then exit 1; fi
    grep -Eq 'unsupported callback|unsupported C ABI' err
done
cat > table.cpp <<'EOF'
using Fn = int (*)(int);
struct Entry {const char* name; Fn call; int* storage;};
static int local(int a) { return a*3; }
extern "C" int remote(int);
extern "C" int x;
static int local_data = 23;
static const Entry rows[] = {{"local",local,&local_data},{"remote",remote,&x},{nullptr,nullptr,nullptr}};
static Entry mutable_rows[] = {{"remote",remote,&x},{"local",local,&local_data}};
extern "C" const Entry* get() {return rows;}
extern "C" Entry* change() {return mutable_rows;}
extern "C" int invoke(int i,int v) { return rows[i].call(v); }
extern "C" int fixed(int v) { return rows[0].call(v); }
EOF
cat > client.cpp <<'EOF'
#include <cstring>
using Fn = int (*)(int);
struct Entry {const char* name; Fn call; int* storage;};
extern "C" {
int remote(int a){return a*7;}
int x=11;
const Entry* get();
Entry* change();
int invoke(int,int);
int fixed(int);
}
int main(){
 auto r=get(); auto c=change();
 if(!r[0].call||!r[1].call||r[2].call||r[2].storage||r[2].name) return 1;
 if(r[0].call(14)!=42||r[1].call!=remote||r[1].call(6)!=42)return 2;
 if(r[0].storage!=c[1].storage || r[1].storage!=&x || *r[0].storage!=23 || *r[1].storage!=11)return 3;
 if(strcmp(r[0].name,"local")||strcmp(r[1].name,"remote"))return 4;
 if(c[0].call!=r[1].call||c[1].call!=r[0].call)return 5;
 if(invoke(0,14)!=42||invoke(1,6)!=42||fixed(14)!=42)return 6;
 *c[0].storage=44; c[0].call=c[1].call;
 if(x!=44||c[0].call(14)!=42||r[1].call(6)!=42)return 7;
}
EOF
for opt in -O0 -O3; do
    "$c" --native-object -fnative-cxx -c "$opt" table.cpp -o table.o
    g++ -shared -Wl,-z,text table.o -o libtable.so
    g++ client.cpp -L. -ltable '-Wl,-rpath,$ORIGIN' -o testtable
    ./testtable
done
cat > standard.c <<'EOF'
#include <stdlib.h>
static int cmp(const void *a, const void *b) {
    const int x=*(const int*)a, y=*(const int*)b;
    return (x>y)-(x<y);
}
int main(void) {
    int data[7]={1,-2,4,7,0,3,-9}, a=3, b=8;
    qsort(data,7,sizeof(int),cmp);
    for (int i=0;i<6;i++) if (data[i]>data[i+1]) return 1;
    if (bsearch(&a,data,7,sizeof(int),cmp)!=&data[4]) return 2;
    if (bsearch(&b,data,7,sizeof(int),cmp)) return 3;
    return data[0]!=-9 || data[4]!=3 || data[6]!=7;
}
EOF
for opt in -O0 -O3; do
    "$c" --native-object "$opt" -c standard.c -o standard.o
    cc standard.o -o standard
    ./standard
done
echo 'native callback tests passed'
