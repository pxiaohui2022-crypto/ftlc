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

cat >audit.c <<'END'
#include <stdio.h>
#include <stdlib.h>
static int *base, calls;
void publish(int *b){base=b;}
int done(void){return calls==5;}
extern void __real_GOMP_target_update_ext(int,unsigned long,void**,unsigned long*,unsigned short*,unsigned,void**);
void __wrap_GOMP_target_update_ext(int dev,unsigned long n,void **p,unsigned long *bytes,unsigned short *k,
                                  unsigned flags,void **deps) {
    static const int counts[]={4,4,6,2,3};
    static const int offsets[][6]={{1,4,7,10},{0,3,6,9},{0,2,4,12,14,16},{7,19},{1,3,5}};
    if (calls>=5 || n!=counts[calls]) {
        fprintf(stderr,"bad update count at %d, got %lu\n",calls,n); exit(1);
    }
    unsigned bits=0;
    for (unsigned long j=0;j<n;++j) {
        if (k[j]!=(calls%2?514:513) || bytes[j]!=(calls==3?12:4)) {
            fprintf(stderr,"bad update %d row %lu bytes %lu kind %u\n",calls,j,bytes[j],k[j]); exit(2);
        }
        for (int a=0;a<counts[calls];++a) if (base+offsets[calls][a]==p[j]) bits|=1u<<a;
    }
    if (bits!=(1u<<n)-1) {fprintf(stderr,"bad update addresses %d (%u)\n",calls,bits); exit(3);}
    ++calls;
    __real_GOMP_target_update_ext(dev,n,p,bytes,k,flags,deps);
}
END
cat >motion.c <<'END'
#ifdef __cplusplus
extern "C" {
#endif
void publish(int *);
int done(void);
#ifdef __cplusplus
}
#endif
typedef struct {int n; int *p;} S;
static int hits;
static int count(int x){++hits; return x;}
int main(void) {
    int a[12]={0}, rows[4][6]={0};
    S s={3,a};
    publish(a);
#ifdef EQUIVALENT
    #pragma omp target update to(a[1],a[4],a[7],a[10])
    #pragma omp target update from(a[0],a[3],a[6],a[9])
#else
    #pragma omp target update to(a[count(1):count(4):count(3)])
    if (hits!=3) return 4;
    #pragma omp target update from(a[::3])
#endif
    publish(&rows[0][0]);
#ifdef EQUIVALENT
    #pragma omp target update to(rows[0][0],rows[0][2],rows[0][4],rows[2][0],rows[2][2],rows[2][4])
    #pragma omp target update from(rows[1][1:3],rows[3][1:3])
#else
    #pragma omp target update to(rows[:2:2][0: :2])
    #pragma omp target update from(rows[1:2:2][1:3])
#endif
    publish(a);
#ifdef EQUIVALENT
    #pragma omp target update to(a[1],a[3],a[5])
#else
    #pragma omp target update to(s.p[1:s.n:2])
#endif
    return !done();
}
END
cp motion.c motion.cpp
"$cc" -O2 -c audit.c -o audit.o
for ext in c cpp; do
    host=$cc
    std=-std=c17
    if [ "$ext" = cpp ]; then host=$cxx; std=-std=c++20; fi
    for opt in -O0 -O3; do
        for compiler in "$c" "$host"; do
            # GCC 16 rejects stride syntax. Compare equivalent explicit lists.
            flags=
            if [ "$compiler" = "$host" ]; then
                if [ "$("$host" -dumpversion | cut -d. -f1)" -lt 16 ]; then continue; fi
                flags=-DEQUIVALENT
            fi
            "$compiler" "$std" "$opt" -fopenmp $flags -c "motion.$ext" -o motion.o
            "$host" -fopenmp -Wl,--wrap=GOMP_target_update_ext audit.o motion.o -o motion
            timeout 10s ./motion
        done
    done
    reject() {
        printf 'void bad(int *p){ int a[8];\n#pragma omp target %s\n{}\n}\n' "$1" >"bad.$ext"
        if "$c" "$std" -fopenmp -c "bad.$ext" -o bad.o 2>err; then exit 1; fi
        grep -Fq "$2" err || { cat err; exit 1; }
    }
    reject 'update to(a[:3:0])' 'invalid OpenMP target update length or stride'
    reject 'update from(a[:3:-1])' 'invalid OpenMP target update length or stride'
    reject 'update to(a[0:-1:2])' 'invalid OpenMP target update length or stride'
    reject 'update from(p[0: :2])' 'pointer section requires a length'
    reject 'map(to:a[0:3:2])' 'stride requires target update'
done
echo 'OpenMP target strided update tests passed'
