#!/bin/sh
set -eu
ulimit -c 0
c=$(realpath "$1")
cc=${CC:-gcc}
cxx=${CXX:-g++}
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
cd "$d"
export OMP_TARGET_OFFLOAD=DISABLED OMP_NUM_THREADS=3 OMP_DYNAMIC=false OMP_WAIT_POLICY=passive

cat >use.c <<'EOF'
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <math.h>
#include <assert.h>
#ifdef __cplusplus
extern "C"
#endif
int foreign(int seed, double x, int fail) {
    if(fail) assert(x<0);
    if (seed) { srand(seed); return rand(); }
    int pass=0;
    #pragma omp parallel num_threads(3) reduction(+:pass)
    {
        const char *s=getenv("FTLC_SHARED_TEST");
        int e=0, q=0;
        double mant=frexp(x,&e), integral=0;
        double f=modf(x,&integral);
        double rem=remquo(x,4.,&q);
        assert(rem!=0);
        if(time(0)>0 && s && !strcmp(s,"ready") && fabs(-x)==x &&
           e==4 && mant==.8125 && ldexp(mant,e)==x && scalbn(mant,e)==x &&
           f==0 && integral==13 && rem==1 && (q&7)==3) ++pass;
    }
    return pass;
}
EOF
cat >host.c <<'EOF'
#include <stdlib.h>
int foreign(int,double,int);
int main(int argc, char** argv) {
    if(argc>1) return foreign(0,13,1);
    srand(31);
    int first=rand(), second=rand();
    srand(9);
    if(foreign(31,13,0)!=first || rand()!=second) return 1;
    if(setenv("FTLC_SHARED_TEST","ready",1)) return 2;
    return foreign(0,13,0)!=3;
}
EOF
cp use.c use.cpp
for opt in -O0 -O3; do
    for src in use.c use.cpp; do
        "$c" -fopenmp -fPIC "$opt" -shared "$src" -lm -o libtest.so
        "$cc" "$opt" host.c -L. -ltest -Wl,-rpath,'$ORIGIN' -o run
        ./run
        rc=0
        ./run fail 2>err || rc=$?
        test "$rc" = 134 && grep -q 'x.*<.*0' err || { cat err; exit 1; }
        nm -D libtest.so | grep -q ' U __assert_fail'
        nm -D libtest.so | grep -q ' U rand@'
    done
done
