#!/bin/sh
set -eu
export LC_ALL=C
c=$(realpath "$1")
host=${CXX:-c++}
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
cd "$d"

# Both objects use the same compiler helpers, including the generic-width
# versions. Their local definitions must not collide or escape into the ABI.
cat > bits.cpp <<'EOF'
#ifdef WITH_STD
import std;
#endif
extern "C" void KERNEL(unsigned long long x, unsigned long long *r) {
    unsigned int lo=x;
    unsigned long l=x;
    unsigned short s=x;
    unsigned char b=x;
    r[0]=lo ? __builtin_clz(lo) : 32;
    r[1]=lo ? __builtin_ctz(lo) : 32;
    r[2]=__builtin_popcount(lo);
    r[3]=__builtin_parity(lo);
    r[4]=__builtin_ffs((int)lo);
    r[5]=__builtin_clrsb((int)lo);
    r[6]=l ? __builtin_clzl(l) : 64;
    r[7]=l ? __builtin_ctzl(l) : 64;
    r[8]=__builtin_popcountl(l);
    r[9]=__builtin_parityl(l);
    r[10]=__builtin_ffsl((long)l);
    r[11]=__builtin_clrsbl((long)l);
    r[12]=x ? __builtin_clzll(x) : 64;
    r[13]=x ? __builtin_ctzll(x) : 64;
    r[14]=__builtin_popcountll(x);
    r[15]=__builtin_parityll(x);
    r[16]=__builtin_ffsll((long long)x);
    r[17]=__builtin_clrsbll((long long)x);
    r[18]=__builtin_clzg(b,71);
    r[19]=__builtin_ctzg(s,72);
    r[20]=__builtin_popcountg(b);
    r[21]=__builtin_parityg(s);
    r[22]=__builtin_ffsg((signed char)b);
    r[23]=__builtin_clrsbg((short)s);
    r[24]=__builtin_bswap16(s);
    r[25]=__builtin_bswap32(lo);
    r[26]=__builtin_bswap64(x);
    r[27]=__builtin_rotateleft8(b,3);
    r[28]=__builtin_rotateright16(s,7);
    r[29]=__builtin_rotateleft32(lo,17);
    r[30]=__builtin_rotateright64(x,41);
    r[31]=__builtin_popcountll(lo);
    r[32]=__builtin_popcountll((int)lo);
    r[33]=__builtin_popcountg(lo);
}
EOF
cat > check.cpp <<'EOF'
#include <bit>
#include <cstdio>
using Word=unsigned long long;
extern "C" void base(Word,Word*);
extern "C" void tuned(Word,Word*);
template<class T> int first(T x) { return x ? std::countr_zero(x)+1 : 0; }
template<class T> int redundant(T x) { return std::countl_zero(x)+std::countl_one(x)-1; }
template<class T> void counts(T x, Word* out) {
    out[0]=std::countl_zero(x); out[1]=std::countr_zero(x);
    out[2]=std::popcount(x); out[3]=std::popcount(x)&1;
    out[4]=first(x); out[5]=redundant(x);
}
int check(Word x) {
    unsigned lo=x;
    unsigned short s=x;
    unsigned char b=x;
    Word ref[34], a[34]{}, t[34]{};
    counts(lo,ref); counts((unsigned long)x,ref+6); counts(x,ref+12);
    ref[18]=b ? std::countl_zero(b) : 71;
    ref[19]=s ? std::countr_zero(s) : 72;
    ref[20]=std::popcount(b); ref[21]=std::popcount(s)&1;
    ref[22]=first(b); ref[23]=redundant(s);
    ref[24]=std::byteswap(s); ref[25]=std::byteswap(lo); ref[26]=std::byteswap(x);
    ref[27]=std::rotl(b,3); ref[28]=std::rotr(s,7);
    ref[29]=std::rotl(lo,17); ref[30]=std::rotr(x,41);
    ref[31]=std::popcount(lo);
    ref[32]=std::popcount(static_cast<Word>((int)lo));
    ref[33]=std::popcount(lo);
    base(x,a); tuned(x,t);
    for (int i=0; i<34; ++i) if (a[i]!=ref[i] || t[i]!=ref[i]) {
        std::fprintf(stderr, "x=%llx index=%d expected=%llu base=%llu tuned=%llu\n",x,i,ref[i],a[i],t[i]);
        return 1;
    }
    return 0;
}
int main() {
    if (check(0) || check(~0ull)) return 1;
    for (int i=0; i<64; ++i) if (check(1ull<<i) || check(~(1ull<<i))) return 1;
    Word x=42;
    for (int i=0; i<4096; ++i) {
        x=x*6364136223846793005ull+1;
        if (check(x)) return 1;
    }
}
EOF
"$host" -O2 -std=c++23 -c check.cpp -o check.o
for level in -O0 -O3; do
    "$c" --native-link -std=c++26 -fPIC "$level" -march=x86-64 -DKERNEL=base -c bits.cpp -o base.o
    "$c" --native-link -std=c++26 -fPIC "$level" -march=native -fmodules -DWITH_STD -DKERNEL=tuned -c bits.cpp -o tuned.o
    if nm -g base.o tuned.o | grep -Eq '(__builtin_|__ftl_|__popcount)'; then exit 1; fi
    "$host" check.o base.o tuned.o -o run
    ./run
done

# The unsuffixed 32-bit names must reach the bit-instruction lowering,
# even on baseline x86-64 without LZCNT or BMI.
cat > scans.cpp <<'EOF'
extern "C" int leading(unsigned x){return __builtin_clz(x);}
extern "C" int trailing(unsigned x){return __builtin_ctz(x);}
EOF
"$c" --native-link -std=c++26 -O3 -march=x86-64 -c scans.cpp -o scans.o
objdump -d --disassemble=leading scans.o | grep -Eq '(bsr|lzcnt)[[:space:]]+%e'
objdump -d --disassemble=trailing scans.o | grep -Eq '(bsf|tzcnt)[[:space:]]+%e'

cat > pop.cpp <<'EOF'
#include <bit>
extern "C" int population(unsigned x){return std::popcount(x);}
EOF
"$c" --native-link -std=c++26 -O3 -march=x86-64 -mpopcnt -c pop.cpp -o pop.o
objdump -d --disassemble=population pop.o | grep -Eq 'popcnt[[:space:]]+%e'
echo 'native bit builtin tests passed'
