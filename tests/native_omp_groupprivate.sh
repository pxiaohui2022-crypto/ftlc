#!/bin/sh
# GCC 16 parses groupprivate but does not implement it. Check independent
# addresses, arithmetic and allocation balance on the host implementation.
set -eu
ulimit -c 0
c=$(realpath "$1")
cc=${CC:-gcc}
cxx=${CXX:-g++}
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
cd "$d"
export OMP_TARGET_OFFLOAD=DISABLED OMP_DYNAMIC=false OMP_THREAD_LIMIT=8 FTLC_NOCACHE=1

cat >audit.c <<'END'
#include <omp.h>
#include <stdatomic.h>
static atomic_int count,freed;
extern void *__real_omp_aligned_alloc(unsigned long,unsigned long,omp_allocator_handle_t);
extern void __real_omp_free(void*,omp_allocator_handle_t);
void *__wrap_omp_aligned_alloc(unsigned long a,unsigned long n,omp_allocator_handle_t h) {
    void *p=__real_omp_aligned_alloc(a,n,h);
    if (p) ++count;
    return p;
}
void __wrap_omp_free(void* p,omp_allocator_handle_t h) {
    if (p) ++freed;
    __real_omp_free(p,h);
}
int leaked(void) { return !count || count!=freed; }
END
cat >group.h <<'END'
#include <omp.h>
#ifdef __cplusplus
extern "C" {
#define NOEX noexcept
#else
#define NOEX __attribute__((__nothrow__))
#endif
extern int value;
extern int slots[4];
#pragma omp groupprivate(value,slots) device_type(any)
int *address(void) NOEX;
int *slot(int i) NOEX;
int leaked(void) NOEX;
#ifdef __cplusplus
}
#endif
END
cat >owner.c <<'END'
#include "group.h"
int value, slots[4];
int *address(void) NOEX { return &value; }
int *slot(int i) NOEX { return slots+i; }
END
cat >cases.c <<'END'
#include "group.h"
#ifdef __cplusplus
namespace ns {
struct A {
    static int item;
    #pragma omp groupprivate(item)
};
int A::item;
int other;
#pragma omp groupprivate(other)
}
#endif
static int test(void) {
    static int local;
    #pragma omp groupprivate(local) device_type(host)
    int bad=0, sum=0;
    value=123; local=45; slots[0]=9;
    #ifdef __cplusplus
    ns::other=314; ns::A::item=159;
    #endif
    #pragma omp teams num_teams(4) thread_limit(4) reduction(+:bad,sum)
    {
        int rank=omp_get_team_num();
        value=10+rank;
        local=20+rank;
        #ifdef __cplusplus
        ns::other=rank; ns::A::item=rank+1;
        #endif
        int* base=address();
        #pragma omp parallel num_threads(4) default(none) shared(base,rank) reduction(+:bad)
        {
            int t=omp_get_thread_num();
            if (omp_get_num_threads()!=4 || address()!=base || base!=&value || local!=20+rank) ++bad;
            #ifdef __cplusplus
            if (ns::other!=rank || ns::A::item!=rank+1) ++bad;
            #endif
            *slot(t)=100*rank+t;
            #pragma omp barrier
            if (slots[3-t]!=100*rank+3-t) ++bad;
            #pragma omp task
            {
                #pragma omp atomic
                value+=2;
            }
        }
        sum+=value;
    }
    if (bad || sum!=78 || value!=123 || local!=45 || slots[0]!=9) return 1;
    #ifdef __cplusplus
    if (ns::other!=314 || ns::A::item!=159) return 2;
    #endif
    int result[4]={0};
    #pragma omp target teams num_teams(4) map(tofrom:result[0:4])
    {
        int rank=omp_get_team_num();
        *address()=rank+4;
        result[rank]=value*value;
    }
    for(int i=0;i<4;++i) if (result[i]!=(i+4)*(i+4)) return 3;
    int answer=0;
    #pragma omp parallel num_threads(2)
    #pragma omp single
    {
        #pragma omp target nowait map(tofrom:answer)
        { *address()=19; answer=value+1; }
        #pragma omp taskwait
    }
    if (answer!=20 || value!=123) return 4;
    int shadow=11;
    { int value=shadow; if(value!=11 || *address()!=123) return 5; }
    return leaked() ? 6 : 0;
}
int main(void) { return test(); }
END
cp cases.c cases.cpp
cp owner.c owner.cpp
"$cc" -std=c17 -O2 -fopenmp -c audit.c -o audit.o
for lang in c cpp; do
    if [ "$lang" = c ]; then std=c17; else std=c++20; fi
    for opt in -O0 -O3; do
        "$c" -fopenmp -std="$std" "$opt" -c cases."$lang" -o cases.o
        for ext in c cpp; do
            if [ "$ext" = c ]; then owner=c17; else owner=c++20; fi
            "$c" -fopenmp -std="$owner" "$opt" -c owner."$ext" -o owner.o
            "$cxx" -fopenmp -Wl,--wrap=omp_aligned_alloc,--wrap=omp_free cases.o owner.o audit.o -o run
            ./run
        done
    done
    bad() {
        printf '%b\n' "$1" >bad."$lang"
        if "$c" -std="$std" -fopenmp -c bad."$lang" -o bad.o 2>log; then
            echo "accepted invalid groupprivate program"; cat bad."$lang"; exit 1
        fi
        grep -q "$2" log || { cat log; exit 1; }
    }
    bad 'int x=0;\n#pragma omp groupprivate(x)' 'has an initializer'
    bad 'void f(void){int x;\n#pragma omp groupprivate(x)\n}' 'requires static storage'
    bad 'int x;\nvoid f(void){\n#pragma omp groupprivate(x)\n}' 'same scope'
    bad 'int x; int f(void){return x;}\n#pragma omp groupprivate(x)' 'after first use'
    bad 'int x;\n#pragma omp groupprivate(x,x)' 'duplicate OpenMP groupprivate'
    bad 'int x;\n#pragma omp groupprivate(x) device_type(foo)' 'invalid OpenMP groupprivate device_type'
    bad 'int x;\n#pragma omp groupprivate(x)\n#pragma omp declare target enter(x)' 'conflicting OpenMP groupprivate'
    bad 'int x;\n#pragma omp groupprivate(x)\nvoid f(void){\n#pragma omp parallel private(x)\n{x=3;}\n}' 'groupprivate variable in OpenMP'
    bad 'int x;\n#pragma omp groupprivate(x)\nvoid f(void){\n#pragma omp target map(to:x)\n{x=3;}\n}' 'groupprivate variable in OpenMP'
done
echo 'native OpenMP groupprivate passed'
