#!/bin/sh
# Native C/C++ allocation, including actual allocator handles, object lifetime
# and placement of private arrays, firstprivate tasks and reduction storage.
set -eu
ulimit -c 0
c=$(realpath "$1")
cc=${CC:-gcc}
cxx=${CXX:-g++}
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
cd "$d"
export FTLC_NOCACHE=1 OMP_DYNAMIC=false OMP_NUM_THREADS=4 OMP_WAIT_POLICY=PASSIVE
unset FTL_TEST_FAIL

cat >monitor.c <<'END'
#include <omp.h>
#include <stdlib.h>
#include <stdio.h>
extern void* __real_omp_aligned_alloc(size_t,size_t,omp_allocator_handle_t);
extern void __real_omp_free(void*,omp_allocator_handle_t);
static int busy, count, released, active;
static void *slots[128];
static int owner[128];
static omp_allocator_handle_t expected;
static int same_thread;
static void lock(void){while (__atomic_test_and_set(&busy,__ATOMIC_ACQUIRE)) {}}
static void unlock(void){__atomic_clear(&busy,__ATOMIC_RELEASE);}
void begin(omp_allocator_handle_t h,int thread) {
    if (active) abort();
    expected=h; same_thread=thread; count=released=0;
}
int balanced(int total) {
    if (count!=total || released!=total || active) {
        fprintf(stderr,"wanted %d, got %d allocations, %d releases, %d active\n",total,count,released,active);
        return 0;
    }
    return 1;
}
void *__wrap_omp_aligned_alloc(size_t align,size_t bytes,omp_allocator_handle_t h) {
    if (getenv("FTL_TEST_FAIL")) return NULL;
    if (h!=expected || align!=128 || !bytes) abort();
    void *p=__real_omp_aligned_alloc(align,bytes,h);
    if (!p || (unsigned long)p%128) abort();
    lock();
    if (active>=128) abort();
    slots[active]=p; owner[active]=omp_get_thread_num();
    ++active; ++count;
    unlock();
    return p;
}
void __wrap_omp_free(void *p,omp_allocator_handle_t h) {
    lock();
    int i=0;
    while (i<active && slots[i]!=p) ++i;
    if (h!=expected || i>=active || (same_thread && owner[i]!=omp_get_thread_num())) abort();
    --active; ++released;
    slots[i]=slots[active]; owner[i]=owner[active];
    unlock();
    __real_omp_free(p,h);
}
END

cat >all.c <<'END'
#include <omp.h>
#ifdef CHECK_ALLOC
#ifdef __cplusplus
extern "C" {
#endif
void begin(omp_allocator_handle_t,int);
int balanced(int);
#ifdef __cplusplus
}
#endif
#else
#define begin(h,t) ((void)0)
#define balanced(t) 1
#endif
static int run(omp_allocator_handle_t h) {
    int left=7,x[17]={9},y=5,total=0,last=0,err=0;
    begin(h,1);
    #pragma omp parallel for num_threads(4) default(none) private(left) firstprivate(x,y) lastprivate(last) reduction(+:total,err) allocate(allocator(h),align(128):x,y,total,last,left)
    for (int i=0;i<128;++i) {
        if (((unsigned long)&x | (unsigned long)&y | (unsigned long)&total | (unsigned long)&left | (unsigned long)&last)%128) ++err;
        left=i+x[0];
        last=i;
        total+=left+y;
    }
    if (!balanced(20) || err || x[0]!=9 || y!=5 || left!=7 || last!=127 || total!=128*14+127*64) return 1;
    int counts[8]={0};
    begin(h,1);
    #pragma omp parallel for num_threads(4) reduction(+:counts[0:8],err) allocate(align(128),allocator(h):counts)
    for(int i=0;i<1024;++i) {
        if ((unsigned long)&counts[0]%128!=0) ++err;
        ++counts[i%8];
    }
    for(int i=0;i<8;++i) if(counts[i]!=128) return 2;
    if (!balanced(4) || err) return 3;
    int task[13]={0};
    begin(h,0);
    #pragma omp parallel num_threads(4)
    #pragma omp single
    {
        for(int i=0;i<13;++i) {
            #pragma omp task firstprivate(i,y) private(left) shared(task) allocate(allocator(h),align(128):y,left)
            {
                left=y+i;
                task[i]=((unsigned long)&y|(unsigned long)&left)%128 ? -1 : left;
            }
        }
    }
    for(int i=0;i<13;++i) if(task[i]!=5+i) return 4;
    if (!balanced(26)) return 5;
    begin(omp_null_allocator,1);
    #pragma omp parallel num_threads(4) private(left) allocate(align(128):left) reduction(+:err)
    { if ((unsigned long)&left%128) ++err; }
    return err || !balanced(4) ? 6 : 0;
}
int main(void){
    omp_alloctrait_t attrs[]={{omp_atk_alignment,64}};
    omp_allocator_handle_t h=omp_init_allocator(omp_default_mem_space,1,attrs);
    if (!h) return 7;
    int result=run(h);
    omp_destroy_allocator(h);
    return result;
}
END

cat >life.c <<'END'
#include <omp.h>
#ifdef __cplusplus
extern "C" {
#endif
void begin(omp_allocator_handle_t,int);
int balanced(int);
#ifdef __cplusplus
}
static int active,invalid;
struct Guard {
    int v;
    Guard(int n):v(n) { if ((unsigned long)this%128) ++invalid; ++active; }
    ~Guard() { if (v!=31) ++invalid; --active; }
};
#endif
static int scope(omp_allocator_handle_t h,int n) {
    int a[7]={1,2,3};
    #pragma omp allocate(a) allocator(h) align(128)
#ifdef __cplusplus
    Guard b(31);
#else
    int b[n][4];
#endif
    #pragma omp allocate(b) align(128) allocator(h)
    if (a[1]!=2 || (unsigned long)&a%128 || (unsigned long)&b%128) return 1;
#ifdef __cplusplus
    if (active!=1 || b.v!=31) return 2;
#else
    b[n-1][3]=4;
    if (sizeof(b)!=n*sizeof(int)*4 || b[n-1][3]!=4) return 3;
#endif
    if (n==7) return 0;
    { int c=9;
      #pragma omp allocate(c) allocator(h) align(128)
      if ((unsigned long)&c%128 || c!=9) return 4;
    }
    return 0;
}
int main(void) {
    omp_allocator_handle_t h=omp_default_mem_alloc;
    begin(h,1);
    if (scope(h,7) || scope(h,17)) return 1;
#ifdef __cplusplus
    if (active || invalid) return 2;
#endif
    return balanced(5)?0:3;
}
END

cat >taskclass.cpp <<'END'
#include <omp.h>
static int live=0,copies=0,frees=0,wrong=0;
struct S {
 int x;
 S(int n):x(n) {__atomic_add_fetch(&live,1,0);}
 S(const S& o):x(o.x) {
   __atomic_add_fetch(&live,1,0); __atomic_add_fetch(&copies,1,0);
   if ((unsigned long)this%128) __atomic_add_fetch(&wrong,1,0);
 }
 ~S(){ __atomic_sub_fetch(&live,1,0); __atomic_add_fetch(&frees,1,0);}
};
int main(){
 int seen[13]={0};
 #pragma omp parallel num_threads(4)
 #pragma omp single
 {
    for(int i=0;i<13;++i) {
      S x(i);
      #pragma omp task firstprivate(x,i) shared(seen) allocate(align(128):x)
      { seen[i]=++x.x; }
      x.x=-1;
    }
 }
 for(int i=0;i<13;++i)if(seen[i]!=i+1)return 1;
 if (wrong)return 2;
 if (copies!=13) return 3;
 return frees!=26||live!=0;
}
END

cat >vla.c <<'END'
#include <omp.h>
static int run(int n) {
    int a[n][3], result=0;
    #pragma omp allocate(a) allocator(omp_default_mem_alloc) align(128)
    if((unsigned long)&a[0][0]%128 || sizeof(a)!=n*12) return 1;
    a[2][1]=7;
    #pragma omp parallel num_threads(4) firstprivate(a) allocate(align(128):a) reduction(+:result)
    {
        if ((unsigned long)&a[0][0]%128==0 && a[2][1]==7 && sizeof(a)==n*12) ++result;
    }
    return result==4?0:2;
}
int main(void) {return run(17);}
END

cp all.c all.cpp
cp life.c life.cpp
"$cc" -fopenmp -O2 -c monitor.c -o monitor.o
for opt in -O0 -O3; do
    for ext in c cpp; do
        host=$cc
        std=-std=c17
        if [ "$ext" = cpp ]; then host=$cxx; std=-std=c++20; fi
        for t in all life; do
            # GCC 16 implements standalone allocate in C only.
            if [ "$t" = all ]; then
                "$host" -fopenmp "$std" "$opt" "$t.$ext" -o ref
                timeout 15s ./ref
            fi
            "$c" -fopenmp "$std" "$opt" -DCHECK_ALLOC -c "$t.$ext" -o alloc.o
            nm -u alloc.o >symbols
            grep -q ' U omp_aligned_alloc$' symbols
            grep -q ' U omp_free$' symbols
            "$host" -fopenmp -Wl,--wrap=omp_aligned_alloc,--wrap=omp_free alloc.o monitor.o -o mixed
            timeout 15s ./mixed
        done
        rc=0
        FTL_TEST_FAIL=1 timeout 5s ./mixed >/dev/null 2>&1 || rc=$?
        test "$rc" = 134 || { echo "missing allocation failure abort, rc=$rc"; exit 1; }
    done
    for host in "$cc" "$c"; do
        "$host" -fopenmp -std=c17 "$opt" vla.c -o vla
        timeout 12s ./vla
    done
    for host in "$cxx" "$c"; do
        "$host" -fopenmp -std=c++20 "$opt" taskclass.cpp -o taskclass
        timeout 12s ./taskclass
    done
done

for ext in c cpp; do
    reject() {
        cat >"bad.$ext" <<END
#include <omp.h>
int bad(void) {
    int x=2,h=3;
    $1
    #pragma omp $2
    { ++x; }
    return 0;
}
END
        if "$c" -fopenmp -c "bad.$ext" -o bad.o 2>err; then exit 1; fi
        grep -Fq "$3" err || { cat err; exit 1; }
    }
    reject '' 'parallel shared(x) allocate(x)' 'requires a clause that privatizes'
    reject '' 'parallel private(x) allocate(align(3):x)' 'positive constant power of two'
    reject '' 'parallel firstprivate(x) allocate(x) allocate(x)' 'repeated OpenMP allocate variable'
    reject '' 'task firstprivate(x) allocate(h:x)' 'expected an OpenMP allocator handle'
    reject '' 'allocate(x) align(0)' 'positive constant power of two'
    reject '++x;' 'allocate(x) align(32)' 'before any executable statement'
    reject '' 'allocate(x) allocator(h)' 'expected an OpenMP allocator handle'
    reject 'omp_allocator_handle_t later=omp_default_mem_alloc;' 'allocate(x) allocator(later)' 'must be declared before'
    reject 'omp_allocator_handle_t later=omp_default_mem_alloc;' 'allocate(x) allocator(h?later:omp_default_mem_alloc)' 'must be declared before'
    cat >"bad.$ext" <<'END'
#include <omp.h>
int x;
#pragma omp allocate(x) allocator(omp_default_mem_alloc)
END
    if "$c" -fopenmp -c "bad.$ext" -o bad.o 2>err; then exit 1; fi
    grep -Fq 'requires an automatic object' err
done
echo 'native OpenMP allocator lifecycle tests passed'
