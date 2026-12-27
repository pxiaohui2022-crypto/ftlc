#!/bin/sh
# Inspect the actual mapping list. The initial-device fallback is allowed
# to share storage and could otherwise make an empty descriptor list pass.
set -eu
ulimit -c 0
c=$(realpath "$1")
cc=${CC:-gcc}
cxx=${CXX:-g++}
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
cd "$d"
export OMP_TARGET_OFFLOAD=DISABLED OMP_DYNAMIC=FALSE OMP_NUM_THREADS=2 FTLC_NOCACHE=1

cat >walk.c <<'END'
int main(void) {
    int cells[6]={1,3,5,7,9,11};
    #pragma omp target update to(iterator(i=0:6:2):cells[i])
    #pragma omp target update from(iterator(int j=5:0:-2):cells[j])
    return cells[0]!=1 || cells[5]!=11;
}
END
cp walk.c walk.cpp
cat >inspect.c <<'END'
#include <stdlib.h>
static int *base, calls;
void publish(int *p) { base=p; }
int done(void) { return calls==4; }
extern void __real_GOMP_target_update_ext(int,unsigned long,void**,unsigned long*,unsigned short*,unsigned,void**);
void __wrap_GOMP_target_update_ext(int dev,unsigned long n,void **data,unsigned long *size,
                                  unsigned short *kind,unsigned flags,void **dep) {
    const unsigned counts[]={3,3,7,1};
    const int indices[][7]={{1,3,5},{5,3,1},{0,1,2,4,5,6,7},{6}};
    if (calls>=4 || n!=counts[calls]) abort();
    unsigned seen=0;
    for (unsigned long j=0;j<n;++j) {
        if ((kind[j]&255)!=(calls==1?2:1) || size[j]!=sizeof(int)) abort();
        for (unsigned k=0;k<n;++k) if (data[j]==base+indices[calls][k]) seen|=1u<<k;
    }
    if (seen!=(1u<<n)-1) abort();
    ++calls;
    __real_GOMP_target_update_ext(dev,n,data,size,kind,flags,dep);
}
END

cat >many.c <<'END'
#ifdef __cplusplus
extern "C" {
#endif
void publish(int *);
int done(void);
#ifdef __cplusplus
}
#endif
static int calls;
static int bound(int x) { ++calls; return x; }
int main(void) {
    int x[8]={0}, *rows[]={x,x+4};
    int i=47;
    publish(x);
    #pragma omp target update to(iterator(i=bound(1):bound(7):bound(2)):x[i])
    if (i!=47 || calls!=3) return 1;
    #pragma omp target update from(iterator(int *p=x+5:x:-2):*p)
    #pragma omp target update to(iterator(long i=0:2,j=0:3):rows[i][j],x[7])
    #pragma omp target update to(iterator(i=2:2):x[i]) to(x[6])
    if (!done()) return 2;
    #pragma omp target map(iterator(i=0:2),tofrom:rows[i][:4]) map(to:rows)
    { rows[0][3]=11; rows[1][1]=19; }
    return i!=47 || x[3]!=11 || x[5]!=19;
}
END
cp many.c many.cpp
"$cc" -O2 -c inspect.c -o inspect.o
for ext in c cpp; do
    host=$cc
    std=-std=c17
    if [ "$ext" = cpp ]; then host=$cxx; std=-std=c++23; fi
    for opt in -O0 -O3; do
        for compiler in "$host" "$c"; do
            "$compiler" "$std" "$opt" -fopenmp -c "walk.$ext" -o walk.o
            "$host" -fopenmp walk.o -o walk
            timeout 10s ./walk
        done
        "$c" "$std" "$opt" -fopenmp -c "many.$ext" -o many.o
        "$host" -fopenmp -Wl,--wrap=GOMP_target_update_ext inspect.o many.o -o many
        timeout 10s ./many
    done
    for spec in 'i=0:2:0' 'i=0:2,i=2:4' 'i=0:2,j=i:4' 'i=0:2:' 'const int i=0:3' 'float i=0:3' 'i=0:3:1.5'; do
        printf 'void bad(void){int a[8];\n#pragma omp target update to(iterator(%s):a[(int)i])\n}\n' "$spec" >"bad.$ext"
        if "$c" "$std" -fopenmp -c "bad.$ext" -o bad.o 2>err; then
            cat "bad.$ext" >&2
            exit 1
        fi
        grep -q 'OpenMP' err || { cat err >&2; exit 1; }
    done
done
echo 'OpenMP target iterator tests passed'
