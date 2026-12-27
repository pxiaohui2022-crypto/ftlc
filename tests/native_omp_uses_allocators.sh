#!/bin/sh
# Exercise the allocator lifecycle across GOMP_target_ext, including deferred
# firstprivate copies, and check that the encountering handle is unchanged.
set -eu
ulimit -c 0
c=$(realpath "$1")
cc=${CC:-gcc}
cxx=${CXX:-g++}
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
cd "$d"
export OMP_TARGET_OFFLOAD=DISABLED OMP_DYNAMIC=false FTLC_NOCACHE=1 OMP_NUM_THREADS=3

cat >check.c <<'END'
#include <omp.h>
#include <stdlib.h>
static int created, destroyed, allocated, released;
static omp_allocator_handle_t active;
static void *slot;
extern omp_allocator_handle_t __real_omp_init_allocator(omp_memspace_handle_t,int,const omp_alloctrait_t*);
extern void __real_omp_destroy_allocator(omp_allocator_handle_t);
extern void *__real_omp_aligned_alloc(size_t,size_t,omp_allocator_handle_t);
extern void __real_omp_free(void*,omp_allocator_handle_t);
omp_allocator_handle_t __wrap_omp_init_allocator(omp_memspace_handle_t m,int n,const omp_alloctrait_t *t) {
    if (active || m!=omp_default_mem_space || n!=1 || t[0].key!=omp_atk_alignment || t[0].value!=128) abort();
    ++created;
    active=__real_omp_init_allocator(m,n,t);
    if (!active) abort();
    return active;
}
void *__wrap_omp_aligned_alloc(size_t a,size_t n,omp_allocator_handle_t h) {
    if (slot || !active || h!=active || n!=sizeof(int)) abort();
    slot=__real_omp_aligned_alloc(a,n,h);
    if (!slot || (unsigned long)slot%128) abort();
    ++allocated;
    return slot;
}
void __wrap_omp_free(void *p,omp_allocator_handle_t h) {
    if (h!=active || !slot || p!=slot) abort();
    __real_omp_free(p,h);
    ++released;
    slot=0;
}
void __wrap_omp_destroy_allocator(omp_allocator_handle_t h) {
    if (slot || !active || h!=active || released!=created) abort();
    ++destroyed;
    __real_omp_destroy_allocator(h);
    active=omp_null_allocator;
}
int complete(void){return created==2 && destroyed==2 && allocated==2 && released==2;}
END
cat >custom.c <<'END'
#include <omp.h>
#ifdef __cplusplus
extern "C"
#endif
int complete(void);
int main(void) {
    const omp_alloctrait_t settings[]={{omp_atk_alignment,128}};
    omp_allocator_handle_t h=omp_default_mem_alloc;
    int x=3, out=0, bad=0;
    #pragma omp target uses_allocators(traits(settings),memspace(omp_default_mem_space): h) firstprivate(x) allocate(allocator(h),align(128): x) map(from:out,bad)
    {
        out=x+8;
        bad=(unsigned long)&x%128 || h==omp_default_mem_alloc;
    }
    if (out!=11 || x!=3 || bad || h!=omp_default_mem_alloc) return 1;
    #pragma omp target nowait uses_allocators(h(settings),omp_default_mem_alloc) private(x) allocate(h:x) map(from:out,bad)
    {
        x=80;
        out=x+1;
        bad=(unsigned long)&x%128 || h==omp_default_mem_alloc;
    }
    #pragma omp taskwait
    if (out!=81 || x!=3 || bad || h!=omp_default_mem_alloc) return 2;
    return !complete();
}
END
cat >basic.c <<'END'
#include <omp.h>
#include <stdlib.h>
int main(void) {
    int x=19, out=0;
    #pragma omp target defaultmap(none) uses_allocators(omp_default_mem_alloc) allocate(omp_default_mem_alloc:x) firstprivate(x) map(from:out)
    { x+=3; out=x; }
    if (x!=19 || out!=22) return 1;
    int a[64]={0};
    #pragma omp target teams loop uses_allocators(omp_low_lat_mem_alloc) map(from:a) firstprivate(x) allocate(omp_low_lat_mem_alloc:x)
    for(int i=0;i<64;++i) { x=i+4; a[i]=x; }
    for(int i=0;i<64;++i) if(a[i]!=i+4) return 2;
    int failed=0;
    #pragma omp parallel for reduction(+:failed)
    for(int i=0;i<100;++i) {
        int *p=(int*)malloc(2*sizeof(int));
        if(!p) failed++;
        free(p);
    }
    return failed || x!=19;
}
END
cp basic.c basic.cpp
cp custom.c custom.cpp
cat >class.cpp <<'END'
#include <omp.h>
struct Item {
    int *copies, *destroy;
    Item(int *a,int *b) noexcept : copies(a),destroy(b) {}
    Item(const Item& x) noexcept : copies(x.copies),destroy(x.destroy) {++*copies;}
    ~Item() noexcept {++*destroy;}
};
int main(){
    int copies=0,destroy=0,bad=1;
    Item x(&copies,&destroy);
    #pragma omp target firstprivate(x) map(from:bad) uses_allocators(omp_default_mem_alloc) allocate(allocator(omp_default_mem_alloc),align(128):x)
    { bad=*x.copies!=1 || *x.destroy!=0 || (unsigned long)&x%128; }
    return bad || copies!=1 || destroy!=1;
}
END
"$cc" -O2 -fopenmp -c check.c -o check.o
for ext in c cpp; do
    host=$cc
    std=-std=c17
    if [ "$ext" = cpp ]; then host=$cxx; std=-std=c++20; fi
    for opt in -O0 -O3; do
        for compiler in "$c" "$host"; do
            if [ "$compiler" = "$host" ] && [ "$("$host" -dumpversion | cut -d. -f1)" -lt 16 ]; then continue; fi
            "$compiler" "$std" -fopenmp "$opt" "basic.$ext" -o basic
            timeout 10s ./basic
        done
        "$c" "$std" -fopenmp "$opt" -c "custom.$ext" -o custom.o
        "$host" -fopenmp -Wl,--wrap=omp_init_allocator,--wrap=omp_destroy_allocator \
            -Wl,--wrap=omp_aligned_alloc,--wrap=omp_free custom.o check.o -o custom
        timeout 10s ./custom
        if [ "$ext" = cpp ]; then
            "$c" "$std" -fopenmp "$opt" class.cpp -o class
            timeout 10s ./class
        fi
    done
    reject() {
        cat >"bad.$ext" <<END
#include <omp.h>
int main(void) {
    int x=0;
    omp_allocator_handle_t h=omp_default_mem_alloc;
    omp_alloctrait_t bad[]={{omp_atk_alignment,64}};
    const omp_alloctrait_t varying[]={{omp_atk_alignment,(unsigned long)omp_get_thread_num()}};
    #pragma omp target $1
    { x++; }
    return 0;
}
END
        if "$c" "$std" -fopenmp -c "bad.$ext" -o bad.o 2>err; then echo "accepted $1"; exit 1; fi
        grep -Fq "$2" err || { cat err; exit 1; }
    }
    reject 'uses_allocators(x)' 'expected an OpenMP allocator handle'
    reject 'uses_allocators(h,h)' 'repeated OpenMP uses_allocators'
    reject 'uses_allocators(h) map(to:h)' 'conflicting OpenMP uses_allocators'
    reject 'uses_allocators(omp_default_mem_alloc(bad))' 'modifiers on a predefined'
    reject 'uses_allocators(traits(bad):h)' 'constant array of OpenMP allocation traits'
    reject 'uses_allocators(traits(varying):h)' 'require constant values'
    reject 'firstprivate(x) allocate(x)' 'target allocate requires an allocator'
done
echo 'native OpenMP target uses_allocators tests passed'
