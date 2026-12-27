#!/bin/sh
set -eu
c=$(realpath "$1")
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
cd "$d"
cat > common.h <<'EOF'
typedef struct P { double a,b; } P;
typedef struct Q { int n; } Q;
typedef struct I { long a,b; } I;
typedef struct X { int a; double b; } X;
typedef struct Y { double a; int b; } Y;
typedef struct Pair { float f[2]; } Pair;
typedef struct Nested { Pair a; float b; } Nested;
typedef struct Small { unsigned char c[7]; } Small;
typedef struct Shared { float x; int y; } Shared;
typedef struct Big { long a,b,c; } Big;
typedef struct Large { unsigned char c[83]; } Large;
P swap(P);
int g(Q);
int f(int);
I ints(I,I);
X mixed(Y,int);
Y reversed(X,double);
Nested nested(Nested);
Small bytes(Small);
Shared shared(Shared);
long gprs(int,int,int,int,int,I,int,int);
double xmms(double,double,double,double,double,double,double,P,double,double);
double rollback(int,int,int,int,int,int,X,double,int);
long rollback2(double,double,double,double,double,double,double,double,Y,int);
Big big(Big,long,I,int);
Big hidden(int,int,int,int,I,int,Big);
int large(Large,int,Big);
#ifdef __cplusplus
namespace ns {
struct V { int n; };
V add(V,V);
}
#else
Big make_big(long);
int verify_sret(Big*,long);
#endif
EOF
cat > api.c <<'EOF'
#include "common.h"
P swap(P p) { P q={p.b,p.a}; return q; }
int g(Q q) { return q.n; }
int f(int i) { return i+1; }
I ints(I x,I y) { I z={x.a+y.b,x.b-y.a}; return z; }
X mixed(Y x,int n) { X z={x.b+n,x.a+0.25}; return z; }
Y reversed(X x,double y) { Y z={x.b+y,x.a-2}; return z; }
Nested nested(Nested x) { x.a.f[0]+=x.b; x.b=x.a.f[1]; return x; }
Small bytes(Small x) { x.c[6]+=x.c[0]; return x; }
Shared shared(Shared x) { x.x*=2; x.y-=1; return x; }
long gprs(int a,int b,int c,int d,int e,I p,int x,int y) {
    p.a+=a+b+c+d+e;
    return p.a-p.b+x*10+y;
}
double xmms(double a,double b,double c,double d,double e,double f,double g,P p,double x,double y) {
    return a+b+c+d+e+f+g+p.a-p.b+x*10+y;
}
double rollback(int a,int b,int c,int d,int e,int f,X p,double x,int y) {
    return a+b+c+d+e+f+p.a-p.b+x*10+y;
}
long rollback2(double a,double b,double c,double d,double e,double f,double g,double h,Y p,int x) {
    return (long)(a+b+c+d+e+f+g+h+p.a-p.b+x*10);
}
Big big(Big p,long x,I i,int y) { p.a+=x; p.b+=i.b; p.c+=i.a+y; return p; }
Big hidden(int a,int b,int c,int d,I p,int next,Big z) {
    z.a+=a+b+c+d;
    z.b+=p.b;
    z.c+=p.a+next;
    return z;
}
int large(Large p,int x,Big y) {
    p.c[82]+=x;
    return p.c[0]+p.c[63]+p.c[80]+p.c[81]+p.c[82]+(int)y.c;
}
#ifdef __cplusplus
namespace ns { V add(V a,V b) { return {a.n+b.n}; } }
#else
Big make_big(long n) { Big v={n,n+1,n+2}; return v; }
#endif
EOF
cat > caller.c <<'EOF'
#include "common.h"
int main(void) {
    P p={2,3}, q=swap(p);
    Q v={1};
    if (q.a!=3 || q.b!=2 || p.a!=2 || g(v)!=1 || f(2)!=3) return 1;
    I x={12,4}, y={7,5}, z=ints(x,y);
    if (z.a!=17 || z.b!=-3) return 2;
    Y r={2.5,7};
    X s=mixed(r,3);
    if (s.a!=10 || s.b!=2.75) return 3;
    Y t=reversed(s,1.5);
    if (t.a!=4.25 || t.b!=8) return 4;
    Nested n={{{1.25f,2.5f}},4.0f}, m=nested(n);
    if (m.a.f[0]!=5.25f || m.a.f[1]!=2.5f || m.b!=2.5f || n.b!=4) return 5;
    Small b={{1,2,3,4,5,6,7}}, e=bytes(b);
    for (int j=0; j<7; ++j)
        if (e.c[j]!=j+1+(j==6)) return 6;
    Shared a={-1.25f,-3}, h=shared(a);
    if (h.x!=-2.5f || h.y!=-4) return 7;
    if (gprs(1,2,3,4,5,x,6,7)!=90 || x.a!=12) return 8;
    if (xmms(1,2,3,4,5,6,7,p,8,9)!=116) return 9;
    if (rollback(1,2,3,4,5,6,s,7,8)!=106.25) return 10;
    if (rollback2(1,2,3,4,5,6,7,8,r,9)!=121) return 11;
    Big j={1,2,3}, k=big(j,7,x,5);
    if (k.a!=8 || k.b!=6 || k.c!=20 || j.a!=1) return 12;
    Big l=hidden(1,2,3,4,x,5,j);
    if (l.a!=11 || l.b!=6 || l.c!=20) return 13;
    Large w={{0}};
    w.c[0]=1; w.c[63]=2; w.c[80]=3; w.c[81]=4; w.c[82]=5;
    if (large(w,7,j)!=25 || w.c[82]!=5) return 14;
#ifdef __cplusplus
    if (ns::add({12},{-3}).n!=9) return 15;
#else
    Big dst;
    if (verify_sret(&dst,9) || dst.a!=9 || dst.b!=10 || dst.c!=11) return 16;
#endif
    return 0;
}
EOF
# A normal C caller may ignore RAX. Check the required echo of the hidden
# destination pointer independently of how either compiler consumes it.
cat > verify.S <<'EOF'
.globl verify_sret
verify_sret:
    pushq %rbx
    movq %rdi, %rbx
    call make_big@PLT
    cmpq %rax, %rbx
    setne %al
    movzbl %al, %eax
    popq %rbx
    ret
.section .note.GNU-stack,"",@progbits
EOF
for lang in c cpp; do
    host=${CC:-gcc}
    std=-std=c23
    flags=
    verify=verify.o
    if [ "$lang" = cpp ]; then
        host=${CXX:-g++}
        std=-std=c++23
        flags=-fnative-cxx
        verify=
        cp api.c api.cpp
        cp caller.c caller.cpp
    else
        "$host" -c verify.S -o verify.o
    fi
    for opt in -O0 -O3; do
        for f in api caller; do
            "$host" "$std" "$opt" -fPIC -c "$f.$lang" -o "$f.g.o"
            "$c" --native-link $flags "$std" "$opt" -fPIC -c "$f.$lang" -o "$f.f.o"
        done
        for t in f g; do
            nm -g --defined-only -P "api.$t.o" | awk '$2=="T"{print $1}' | sort > "$t.nm"
            "$host" -shared -Wl,-z,defs,-z,text "api.$t.o" -o "lib$t.so"
        done
        cmp g.nm f.nm
        for caller in f g; do
            for callee in f g; do
                "$host" "caller.$caller.o" $verify -L. "-l$callee" '-Wl,-rpath,$ORIGIN' -o run
                ./run
            done
        done
    done
done
for kind in 'struct A { int n:5; };' 'struct A { int n; ~A() {} };' \
            'struct alignas(16) A { int n; };' 'union A { int n; float f; };' \
            'struct A { A(const A&)=delete; A(A&&)=delete; int n; };' \
            'struct __attribute__((packed)) A { char tag; int n; };' \
            'struct A { A(const A&); int n; };' 'struct A { long double n; };'; do
    echo "$kind int test(A a) { return (int)a.n; }" > bad.cpp
    if "$c" --native-link -fnative-cxx -c bad.cpp -o bad.o 2>err; then exit 1; fi
    grep -q 'unsupported exported C++ definition' err
done
echo 'native aggregate ABI tests passed'
