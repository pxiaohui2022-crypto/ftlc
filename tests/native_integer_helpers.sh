#!/bin/sh
set -eu
export LC_ALL=C
c=$(realpath "$(command -v "$1")")
host=${CXX:-c++}
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
cd "$d"

# Only elementary types cross the ABI. The compiler must support local
# widened intermediates without exporting its internal two-limb helpers.
cat > kernel.cpp <<'EOF'
#ifdef WITH_STD
import std;
#endif
using W = unsigned long;
using U = unsigned __int128;
using S = __int128;
extern "C" void KERNEL(W hi, W lo, W dh, W dl, int shift, W *r) {
    U x=(U(hi)<<64)|lo;
    U y=(U(dh)<<64)|dl;
    if (!y) y=1;
    U z;
    int i=0;
#define SAVE(expr) do { z=(expr); r[i++]=W(z); r[i++]=W(z>>64); } while(0)
    SAVE(x+y); SAVE(x-y); SAVE(x*y);
    SAVE(x&y); SAVE(x|y); SAVE(x^y); SAVE(~x); SAVE(-x);
    SAVE(x<<shift); SAVE(x>>shift); SAVE(S(x)>>shift);
    SAVE(x/y); SAVE(x%y);
    S sy=S(y)==-1 ? 1 : S(y);
    SAVE(S(x)/sy); SAVE(S(x)%sy);
    r[i++]=x<y; r[i++]=S(x)<S(y);
    long small;
    r[i++]=__builtin_mul_overflow(lo,dl,&small);
    r[i++]=W(small);
    int narrow;
    r[i++]=__builtin_add_overflow(hi,dh,&narrow);
    r[i++]=W(narrow);
    U full;
    r[i++]=__builtin_mul_overflow(x,y,&full);
    SAVE(full);
    S signed_sum;
    r[i++]=__builtin_add_overflow(S(x),S(y),&signed_sum);
    SAVE(signed_sum);
    r[i++]=__builtin_sub_overflow(x,y,&small);
    r[i++]=W(small);
#ifdef REFERENCE
    int count=__builtin_popcountl(hi)+__builtin_popcountl(lo);
    int clz=hi ? __builtin_clzl(hi) : lo ? 64+__builtin_clzl(lo) : 145;
    int ctz=lo ? __builtin_ctzl(lo) : hi ? 64+__builtin_ctzl(hi) : 157;
    r[i++]=clz; r[i++]=ctz;
    r[i++]=count; r[i++]=count&1;
    r[i++]=x ? ctz+1 : 0;
    U normalized=S(x)<0 ? ~x : x;
    W high=normalized>>64, low=normalized;
    r[i++]=high ? __builtin_clzl(high)-1 : low ? 63+__builtin_clzl(low) : 127;
#else
    r[i++]=__builtin_clzg(x,145); r[i++]=__builtin_ctzg(x,157);
    r[i++]=__builtin_popcountg(x); r[i++]=__builtin_parityg(x);
    r[i++]=__builtin_ffsg(S(x)); r[i++]=__builtin_clrsbg(S(x));
#endif
}
EOF
cat > check.cpp <<'EOF'
#include <cstdio>
using W=unsigned long;
extern "C" void reference(W,W,W,W,int,W*);
extern "C" void base(W,W,W,W,int,W*);
extern "C" void tuned(W,W,W,W,int,W*);
int check(W hi,W lo,W dh,W dl,int shift) {
    W ref[50]{}, a[50]{}, t[50]{};
    reference(hi,lo,dh,dl,shift,ref);
    base(hi,lo,dh,dl,shift,a);
    tuned(hi,lo,dh,dl,shift,t);
    for(int i=0;i<50;i++) if(a[i]!=ref[i] || t[i]!=ref[i]) {
        std::fprintf(stderr,"x=%lx:%lx y=%lx:%lx shift=%d i=%d expected=%lx base=%lx tuned=%lx\n",
                     hi,lo,dh,dl,shift,i,ref[i],a[i],t[i]);
        return 1;
    }
    return 0;
}
int main() {
    W values[]={0,1,2,~0ul,1ul<<63,(1ul<<63)-1};
    for(W hi:values) for(W lo:values) for(W dh:values) for(W dl:values)
        if(check(hi,lo,dh,dl,(hi+lo+dh+dl)&127)) return 1;
    W seed=21;
    auto next=[&](){return seed=seed*6364136223846793005ul+1;};
    for(int i=0;i<4096;i++) {
        W hi=next(),lo=next(),dh=next(),dl=next();
        if(check(hi,lo,i%2 ? dh : 0,dl,i&127)) return 1;
    }
}
EOF
"$host" -std=c++20 -O2 -DREFERENCE -DKERNEL=reference -c kernel.cpp -o ref.o
"$host" -std=c++20 -O2 -c check.cpp -o check.o
for level in -O0 -O3; do
    "$c" --native-link -std=c++26 "$level" -fPIC -march=x86-64 -DKERNEL=base -c kernel.cpp -o base.o
    "$c" --native-link -std=c++26 "$level" -fPIC -march=native -fmodules -DWITH_STD -DKERNEL=tuned -c kernel.cpp -o tuned.o
    if nm -g base.o tuned.o | grep -Eq '(__builtin_|__ftl_)'; then exit 1; fi
    "$host" check.o ref.o base.o tuned.o -o run
    ./run
done
echo 'native integer helper tests passed'
