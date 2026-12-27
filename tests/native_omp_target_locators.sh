#!/bin/sh
# Host fallback and GNU runtime descriptors are independently observable.
set -eu
ulimit -c 0
c=$(realpath "$1")
cc=${CC:-gcc}
cxx=${CXX:-g++}
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
cd "$d"
export OMP_TARGET_OFFLOAD=DISABLED OMP_DYNAMIC=FALSE OMP_NUM_THREADS=2 FTLC_NOCACHE=1

cat >main.c <<'END'
#pragma omp requires reverse_offload
int main(void) {
    int value=5, *ptr=&value, arr[4]={2,4,6,8}, index=1;
    #pragma omp target enter data map(arr[:4])
    #pragma omp target map(tofrom:*ptr) defaultmap(none)
    { ++*ptr; ptr=0; }
    #pragma omp target map(tofrom:value)
    {
        #pragma omp target device(ancestor:1) map(tofrom:value)
        { value+=7; }
    }
    #pragma omp target map(tofrom:arr[index ? 1 : 0:2])
    { arr[2]+=3; }
    #pragma omp target exit data map(arr[:4])
    return ptr!=&value || value!=13 || arr[2]!=9;
}
END
cp main.c main.cpp
for ext in c cpp; do
    host=$cc
    std=-std=c17
    if [ "$ext" = cpp ]; then host=$cxx; std=-std=c++23; fi
    for opt in -O0 -O3; do
        for compiler in "$host" "$c"; do
            "$compiler" "$std" -fopenmp "$opt" -c "main.$ext" -o main.o
            "$host" -fopenmp main.o -o check
            timeout 10s ./check
        done
    done
done

# GCC 16 does not implement conditional or reference-returning map
# expressions. Check addresses, map kinds and update direction directly.
cat >audit.c <<'END'
#include <stdlib.h>
static int seen;
static void *expect;
void visit(void *ptr) { expect=ptr; }
int done(void) { return seen==4; }
static void check(unsigned long n,void **data,unsigned long *bytes,unsigned short *kinds,int exit_data) {
    const int tags[] = {1,1,2,2};
    if (seen>=4 || n!=1 || data[0]!=expect || bytes[0]!=sizeof(int)
        || (kinds[0]&255)!=tags[seen] || exit_data!=(seen==3)) abort();
    ++seen;
}
extern void __real_GOMP_target_enter_exit_data(int,unsigned long,void**,unsigned long*,unsigned short*,unsigned,void**);
extern void __real_GOMP_target_update_ext(int,unsigned long,void**,unsigned long*,unsigned short*,unsigned,void**);
void __wrap_GOMP_target_enter_exit_data(int dev,unsigned long n,void **data,unsigned long *bytes,
                                      unsigned short *kinds,unsigned flags,void **deps) {
    check(n,data,bytes,kinds,!!(flags&2));
    __real_GOMP_target_enter_exit_data(dev,n,data,bytes,kinds,flags,deps);
}
void __wrap_GOMP_target_update_ext(int dev,unsigned long n,void **data,unsigned long *bytes,
                                  unsigned short *kinds,unsigned flags,void **deps) {
    check(n,data,bytes,kinds,0);
    __real_GOMP_target_update_ext(dev,n,data,bytes,kinds,flags,deps);
}
END
cat >locators.cpp <<'END'
extern "C" void visit(void *);
extern "C" int done();
static int calls;
static int& choose(int &x,int &y,int flag) { ++calls; return flag ? x : y; }
static int update(int flag) {
    int x=19,y=6;
    #pragma omp target map(tofrom:flag ? x : y)
    { x+=5; y+=4; }
    if (x!=(flag ? 24:19) || y!=(flag ? 6:10)) return 1;
    #pragma omp target map(choose(x,y,!flag))
    { x-=2; y-=1; }
    return x!=(flag ? 24:17) || y!=(flag ? 5:10);
}
int main() {
    int x=2,y=9,flag=1;
    visit(&x);
    #pragma omp target enter data map(flag ? x : y)
    #pragma omp target update to(choose(x,y,flag))
    #pragma omp target update from(flag ? x : y)
    #pragma omp target exit data map(choose(x,y,flag))
    if (!done() || calls!=2 || update(0) || update(1) || calls!=4) return 1;
    #pragma omp target defaultmap(none) map((x))
    { x+=6; }
    return x!=8;
}
END
"$cc" -O2 -c audit.c -o audit.o
for opt in -O0 -O3; do
    "$c" -std=c++23 -fopenmp "$opt" -c locators.cpp -o locators.o
    "$cxx" -fopenmp -Wl,--wrap=GOMP_target_update_ext,--wrap=GOMP_target_enter_exit_data audit.o locators.o -o locations
    timeout 10s ./locations
done
reject() {
    printf '%s\n' "$1" >bad.c
    if "$c" -std=c17 -fopenmp -c bad.c -o bad.o 2>err; then
        cat bad.c >&2
        exit 1
    fi
    grep -Eq "$2" err || { cat err >&2; exit 1; }
}
reject 'void f(void){
#pragma omp target device(ancestor:1)
{}
}' 'reverse_offload'
for clause in 'device(ancestor:0)' 'device(ancestor:2)' 'device(ancestor:1) if(1)' 'device(ancestor:1) nowait'; do
    reject "#pragma omp requires reverse_offload
void f(void){
#pragma omp target $clause
{}
}" 'OpenMP.*ancestor'
done
reject '#pragma omp requires reverse_offload
void f(void){
#pragma omp target device(ancestor:1)
{
#pragma omp parallel
{}
}
}' 'reverse-offload'
reject '#include <omp.h>
#pragma omp requires reverse_offload
void f(void){
#pragma omp target device(ancestor:1)
{ (void)omp_get_thread_num(); }
}' 'reverse-offload'
reject 'void f(void){ int x=2;
#pragma omp target update from(x+1)
}' 'address|lvalue'
reject 'void f(void){ int x=2;
#pragma omp target exit data map(to:x)
}' 'invalid OpenMP target map'
echo 'OpenMP target lvalue and reverse-offload tests passed'
