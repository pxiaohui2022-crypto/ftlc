#!/bin/sh
# Host memory placement on libgomp versions without the OpenMP 6.0
# device traits. A null handle passed to omp_alloc would silently select
# the default allocator, so audit both the handle and the forwarded traits.
set -eu
ulimit -c 0
c=$(realpath "$1")
cc=${CC:-gcc}
cxx=${CXX:-g++}
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
cd "$d"
export OMP_TARGET_OFFLOAD=DISABLED FTLC_NOCACHE=1
cat >audit.c <<'END'
#include <omp.h>
#include <assert.h>
static int init,freed,pinned,allocs;
extern omp_allocator_handle_t __real_omp_init_allocator(omp_memspace_handle_t,int,const omp_alloctrait_t*);
extern void __real_omp_destroy_allocator(omp_allocator_handle_t);
extern void *__real_omp_alloc(unsigned long,omp_allocator_handle_t);
omp_allocator_handle_t __wrap_omp_init_allocator(omp_memspace_handle_t m,int n,const omp_alloctrait_t *t) {
    assert(m==omp_default_mem_space);
    for (int i=0;i<n;++i) {
        assert((unsigned)t[i].key>=1 && (unsigned)t[i].key<=8);
        if (t[i].key==omp_atk_pinned && t[i].value==omp_atv_true) ++pinned;
    }
    omp_allocator_handle_t h=__real_omp_init_allocator(m,n,t);
    if (h!=omp_null_allocator) {
        assert(h!=omp_default_mem_alloc);
        ++init;
    }
    return h;
}
void *__wrap_omp_alloc(unsigned long n,omp_allocator_handle_t h) {
    assert(h!=omp_null_allocator && h!=omp_default_mem_alloc);
    ++allocs;
    return __real_omp_alloc(n,h);
}
void __wrap_omp_destroy_allocator(omp_allocator_handle_t h) {
    assert(h!=omp_null_allocator && h!=omp_default_mem_alloc);
    ++freed;
    __real_omp_destroy_allocator(h);
}
int audited(void) {return init>=5 && init==freed && pinned==1 && allocs>=4;}
END
cat >cases.c <<'END'
#include <omp.h>
#include <omp.h>
#ifdef __cplusplus
extern "C"
#endif
int audited(void);
static int valid(omp_allocator_handle_t h) { return h!=omp_null_allocator && h!=omp_default_mem_alloc; }
typedef omp_allocator_handle_t (*create_fn)(omp_memspace_handle_t,int,const omp_alloctrait_t*);
static omp_allocator_handle_t build(create_fn fn, int n, const omp_alloctrait_t *t) {
    return fn(omp_default_mem_space,n,t);
}
int main(void) {
    omp_uintptr_t host=(omp_uintptr_t)omp_get_initial_device();
    omp_alloctrait_t t[]={{omp_atk_target_access,omp_atv_multiple},{omp_atk_pin_device,host},
        {omp_atk_alignment,128},{omp_atk_preferred_device,host},
        {omp_atk_fallback,omp_atv_null_fb},{omp_atk_pool_size,1024}};
    omp_allocator_handle_t h=build(&omp_init_allocator,6,t);
    if (!valid(h)) return 1;
    int *p=(int*)omp_alloc(128,h);
    if (!p || (unsigned long)p%128 || omp_alloc(8192,h)) return 2;
    p[0]=17;
    #pragma omp target map(tofrom:p[:1])
    { p[0]*=3; }
    if (p[0]!=51) return 3;
    omp_free(p,h);
    omp_destroy_allocator(h);

    // Failing to create a handle is distinct from failure to allocate
    // through an existing handle. The latter follows the fallback trait.
    t[4].value=omp_atv_default_mem_fb;
    t[1].value=host+37;
    if (omp_init_allocator(omp_default_mem_space,6,t)!=omp_null_allocator) return 4;
    t[1].value=host;
    t[3].value=host+37;
    if (omp_init_allocator(omp_default_mem_space,6,t)!=omp_null_allocator) return 5;
    t[3].value=host;
    t[0].value=omp_atv_thread;
    if (omp_init_allocator(omp_default_mem_space,6,t)!=omp_null_allocator) return 6;
    t[0].value=omp_atv_single;
    h=omp_init_allocator(omp_default_mem_space,6,t);
    if (!valid(h)) return 7;
    void *q=omp_alloc(8192,h);
    if (!q) return 8;
    omp_free(q,h);
    omp_destroy_allocator(h);

    omp_alloctrait_t align={omp_atk_alignment,512};
    omp_allocator_handle_t backup=omp_init_allocator(omp_default_mem_space,1,&align);
    if (!valid(backup)) return 9;
    omp_alloctrait_t fb[]={{omp_atk_pool_size,64},{omp_atk_fallback,omp_atv_allocator_fb},
        {omp_atk_fb_data,(omp_uintptr_t)backup},{omp_atk_preferred_device,host}};
    h=omp_init_allocator(omp_default_mem_space,4,fb);
    if (!valid(h)) return 10;
    q=omp_alloc(8192,h);
    if (!q || (unsigned long)q%512) return 11;
    omp_free(q,h);
    omp_destroy_allocator(h);
    omp_destroy_allocator(backup);

    // Capability to lock pages depends on the OS and process limits.
    omp_alloctrait_t pin[]={{omp_atk_pin_device,host},{omp_atk_pinned,omp_atv_true},
        {omp_atk_fallback,omp_atv_null_fb}};
    h=omp_init_allocator(omp_default_mem_space,3,pin);
    if (h!=omp_null_allocator) {
        q=omp_alloc(4096,h);
        if (q) omp_free(q,h);
        omp_destroy_allocator(h);
    }
    const omp_alloctrait_t traits[]={{omp_atk_target_access,omp_atv_single},{omp_atk_alignment,128}};
    int value=0,ok=0;
    h=omp_null_allocator;
    #pragma omp target uses_allocators(h(traits)) private(value) allocate(h:value) map(from:ok)
    { ok=valid(h) && !((unsigned long)&value%128); }
    if (!ok || h!=omp_null_allocator) return 12;
    omp_alloctrait_t duplicate[]={{omp_atk_pin_device,host},{omp_atk_pin_device,host}};
    if (omp_init_allocator(omp_default_mem_space,2,duplicate)!=omp_null_allocator) return 13;
    return !audited();
}
END
cp cases.c cases.cpp
"$cc" -O2 -fopenmp -c audit.c -o audit.o
for lang in c cpp; do
    if [ "$lang" = c ]; then host=$cc; std=c17; else host=$cxx; std=c++20; fi
    for opt in -O0 -O3; do
        "$c" -std="$std" "$opt" -fopenmp -Werror -c cases."$lang" -o cases.o
        nm -u cases.o | grep -q ' U omp_init_allocator$'
        "$host" -fopenmp -Wl,--wrap=omp_init_allocator,--wrap=omp_alloc,--wrap=omp_destroy_allocator \
            audit.o cases.o -o run
        ./run
    done
done
echo 'native OpenMP initial-device allocator traits passed'
