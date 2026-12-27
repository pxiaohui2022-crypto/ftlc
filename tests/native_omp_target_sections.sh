#!/bin/sh
# Audit actual libgomp mapping addresses and lengths before the initial-device
# fallback. Host execution alone would hide errors in the map descriptor.
set -eu
ulimit -c 0
c=$(realpath "$1")
cc=${CC:-gcc}
cxx=${CXX:-g++}
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
cd "$d"
export OMP_TARGET_OFFLOAD=DISABLED OMP_DYNAMIC=false FTLC_NOCACHE=1

cat >audit.c <<'END'
#include <stdio.h>
static void *expected;
static unsigned long bytes;
static int fail,count;
void audit(void *p,unsigned long n){expected=p;bytes=n;}
int result(void){return fail || count!=4;}
typedef void (*worker)(void *);
extern void __real_GOMP_target_ext(int,worker,unsigned long,void**,unsigned long*,unsigned short*,unsigned,void**,void**);
void __wrap_GOMP_target_ext(int dev,worker fn,unsigned long n,void **ptr,unsigned long *size,
                           unsigned short *kind,unsigned flags,void **dep,void **args){
    int found=0;
    for (unsigned long i=0;i<n;++i) if (ptr[i]==expected && size[i]==bytes) found++;
    if (found!=1) {
        fprintf(stderr, "map %d expected %p %lu bytes, %d matches\n",count,expected,bytes,found);
        for (unsigned long i=0;i<n;++i) fprintf(stderr,"[%lu] %p %lu %u\n",i,ptr[i],size[i],kind[i]);
        fail=1;
    }
    ++count;
    __real_GOMP_target_ext(dev,fn,n,ptr,size,kind,flags,dep,args);
}
END
cat >cases.c <<'END'
#include <omp.h>
#ifdef __cplusplus
#define EXTERN extern "C"
#else
#define EXTERN extern
#endif
EXTERN void audit(void*, unsigned long);
EXTERN int result(void);
static int used[5]={0};
static __attribute__((noinline)) int arg(int i,int v) { used[i]++; return v; }
static int test(int rows,int cols) {
#ifdef __cplusplus
 int a[4][7];
#else
 int a[rows][cols];
#endif
 int b[3][5][7];
 audit(&a[1][0],(rows-1)*sizeof(a[0]));
 #pragma omp target map(from:a[arg(0,1):arg(1,rows-1)][arg(2,0):arg(3,cols)])
 { for (int i=1;i<rows;++i) for (int j=0;j<cols;++j) a[i][j]=i*10+j; }
 for (int i=0;i<4;++i) if (used[i]!=1) return 10+i;
 for (int i=1;i<rows;++i) for (int j=0;j<cols;++j) if(a[i][j]!=i*10+j) return 20;
 audit(&a[1][2],(cols-2)*sizeof(int));
 #pragma omp target map(tofrom:a[1:1][arg(4,2):])
 { for (int j=2;j<cols;++j) a[1][j]+=7; }
 if (used[4]!=1 || a[1][2]!=19) return 21;
 audit(&b[1][2][0],3*7*sizeof(int));
 #pragma omp target map(from:b[1:1][2:3][:])
 { b[1][2][0]=7; }
 if (b[1][2][0]!=7) return 22;
 audit(&b[2][1][2],sizeof(int));
 #pragma omp target map(from:b[2:1][1:1][2:1])
 { b[2][1][2]=9; }
 if (b[2][1][2]!=9) return 23;
 return result();
}
int main(void){return test(4,7);}
END
cp cases.c cases.cpp
"$cc" -O2 -c audit.c -o audit.o
for ext in c cpp; do
    host=$cc
    std=-std=c17
    if [ "$ext" = cpp ]; then host=$cxx; std=-std=c++20; fi
    for opt in -O0 -O3; do
        for compiler in "$host" "$c"; do
            "$compiler" "$std" -fopenmp "$opt" -c "cases.$ext" -o cases.o
            "$host" -fopenmp -Wl,--wrap=GOMP_target_ext cases.o audit.o -o check
            timeout 10s ./check
        done
    done
    cat >"bad.$ext" <<'END'
void bad(void) {
    int a[5][6];
    #pragma omp target map(from:a[0:3][2:2])
    { a[0][2]=9; }
}
END
    if "$c" "$std" -fopenmp -c "bad.$ext" -o bad.o 2>err; then exit 1; fi
    grep -q 'array section is not contiguous' err
done
echo 'native C and C++ target map section tests passed'
