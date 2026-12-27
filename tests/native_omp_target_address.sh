#!/bin/sh
# Device address clauses with nonzero sections. GCC 16 rejects these list
# items, so compare with independently translated pointers on the host.
set -eu
ulimit -c 0
c=$(realpath "$1")
cc=${CC:-gcc}
cxx=${CXX:-g++}
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
cd "$d"
export OMP_TARGET_OFFLOAD=DISABLED OMP_DYNAMIC=false FTLC_NOCACHE=1

cat >translate.c <<'END'
#include <stdlib.h>
static int translated[3][16];
static int *selected[3];
void expect(int *a,int *x,int *p) {
    selected[0]=a+2;
    selected[1]=x+4;
    selected[2]=p+1;
    translated[2][1]=5;
}
int changed(void) {
    return translated[0][2]==5 && translated[1][7]==7 && translated[2][2]==11;
}
extern void __real_GOMP_target_data_ext(int,unsigned long,void**,unsigned long*,unsigned short*);
void __wrap_GOMP_target_data_ext(int dev,unsigned long n,void **ptr,unsigned long *size,unsigned short *kind) {
    unsigned bitset=0;
    __real_GOMP_target_data_ext(dev,n,ptr,size,kind);
    for (unsigned long i=0;i<n;++i) if (kind[i]==14) {
        int k=0;
        while (k<3 && selected[k]!=ptr[i]) ++k;
        if (k==3 || size[i]!=0) abort();
        ptr[i]=translated[k]+(k==0 ? 2 : k==1 ? 4 : 1);
        bitset|=1u<<k;
    }
    if (bitset!=7) abort();
}
END
cat >address.c <<'END'
#ifdef __cplusplus
extern "C" {
#endif
void expect(int*,int*,int*);
int changed(void);
#ifdef __cplusplus
}
#endif
static int run(int *p,int n) {
#ifdef __cplusplus
    int a[8],x[3][4];
#else
    int a[2*n],x[3][n];
#endif
    int z=0;
    a[2]=3;
    x[1][3]=9;
    expect(a,&x[0][0],p);
    #pragma omp target data map(tofrom:a[2:3],p[1:3],x[1:2][:]) use_device_addr(a[2:3],p[1:3],x[1:2][:])
    {
        #pragma omp target has_device_addr(a[2:3],p[1:3],x[1:2][:]) defaultmap(none) map(from:z)
        { a[2]=p[1]; x[1][3]=7; p[2]=11; z=sizeof(a)+sizeof(x); }
    }
    return a[2]!=3 || x[1][3]!=9 || p[2]!=6 || z!=80 || !changed();
}
int main(void) {
    int p[4]={1,2,6,7};
    return run(p,4);
}
END
cp address.c address.cpp
"$cc" -O2 -c translate.c -o translate.o
for ext in c cpp; do
    host=$cc
    std=-std=c17
    if [ "$ext" = cpp ]; then host=$cxx; std=-std=c++20; fi
    for opt in -O0 -O3; do
        "$c" "$std" -fopenmp "$opt" -c "address.$ext" -o address.o
        "$host" -fopenmp -Wl,--wrap=GOMP_target_data_ext address.o translate.o -o check
        timeout 10s ./check
    done
done
echo 'native C and C++ target array address tests passed'
