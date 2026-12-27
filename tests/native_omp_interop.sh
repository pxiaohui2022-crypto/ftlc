#!/bin/sh
# Check the descriptor before libgomp falls back to omp_interop_none.
set -eu
c=$(realpath "$1")
cc=${CC:-gcc}
cxx=${CXX:-g++}
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
cd "$d"
export OMP_TARGET_OFFLOAD=DISABLED OMP_DYNAMIC=false OMP_THREAD_LIMIT=4 FTLC_NOCACHE=1

cat >audit.c <<'END'
#include <assert.h>
#include <string.h>
static void *a,*b,*c,*p;
static int count;
void observe(void *x, void *y, void *z, void *ptr) { a=x; b=y; c=z; p=ptr; }
int calls(void) { return count; }
extern void __real_GOMP_interop(int,int,void**,const int*,const char**,int,void**,int,void**,unsigned,void**);
void __wrap_GOMP_interop(int dev,int ni,void **init,const int *type,const char **pref,
                         int nu,void **use,int nd,void **destroy,unsigned flags,void **dep) {
    static const unsigned char order[]={128,5,128,0,128,3,128,0,128,2,128,0,0};
    assert((!!ni)==(!!init) && (!!ni)==(!!type) && (!!nu)==(!!use) && (!!nd)==(!!destroy));
    assert(dev==(count==0 ? 0 : -5) && flags==(count==1));
    assert((!!dep)==(count<2 || count==4));
    if (dep) assert(dep[0]==(void*)1 && dep[1]==(count==1 ? 0 : (void*)1) && dep[2]==p);
    assert((!!pref)==(count==2));
    switch(count++) {
    case 0: assert(ni==1 && init[0]==a && type[0]==2 && !nu && !nd); break;
    case 1: assert(!ni && nu==1 && !use[0] && !nd); break;
    case 2:
        assert(ni==2 && init[0]==b && init[1]==c && !nu && !nd);
        assert(type[0]==1 && type[1]==3 && !pref[0] && pref[1] && !memcmp(pref[1],order,sizeof order));
        break;
    case 3: assert(!ni && nu==2 && !use[0] && !use[1] && nd==1 && destroy[0]==c); break;
    case 4: assert(!ni && !nu && nd==1 && destroy[0]==a); break;
    case 5: assert(!ni && !nu && nd==1 && destroy[0]==b); break;
    case 6: assert(ni==2 && !nu && !nd && init[0]==a && init[1]==c && type[0]==2 && type[1]==2); break;
    case 7: assert(!ni && !nu && nd==2 && destroy[0]==a && destroy[1]==c); break;
    default: assert(0);
    }
    __real_GOMP_interop(dev,ni,init,type,pref,nu,use,nd,destroy,flags,dep);
}
END
cat >cases.c <<'END'
#include <omp.h>
#ifdef __cplusplus
extern "C" {
#define NONTHROW noexcept
#else
#define NONTHROW __attribute__((__nothrow__))
#endif
void observe(void*,void*,void*,void*) NONTHROW;
int calls(void) NONTHROW;
#ifdef __cplusplus
}
#endif
static int run(void) {
    int p[32]={0},d=0;
    omp_interop_t a=omp_interop_none,b=omp_interop_none;
    volatile omp_interop_t c=omp_interop_none;
    observe(&a,&b,(void*)&c,p);
    #pragma omp interop init(targetsync:a) device(device_num:d++) depend(inout:p[0:32])
    if (a!=omp_interop_none || d!=1 || omp_get_num_interop_properties(a)) return 1;
    omp_interop_rc_t rc=omp_irc_success;
    if (omp_get_interop_int(a,omp_ipr_device_num,&rc) || rc!=omp_irc_empty) return 2;
    if (omp_get_interop_ptr(a,omp_ipr_targetsync,&rc) || rc!=omp_irc_empty) return 3;
    if (omp_get_interop_str(a,omp_ipr_fr_name,&rc) || rc!=omp_irc_empty) return 4;
    const omp_interop_t view=a;
    #pragma omp interop use(view) nowait depend(in:p[0])
    #pragma omp interop init(target:b) init(prefer_type(omp_ifr_hip,2+1,"cuda_driver"),targetsync,target:c)
    #pragma omp interop use(a,b) destroy(c)
    #pragma omp target nowait depend(inout:p[0:32]) map(tofrom:p[0:32])
    { for (int j=0;j<32;++j) p[j]=5*j+1; }
    #pragma omp interop destroy(a) depend(out:p[0:32])
    for (int j=0;j<32;++j) if (p[j]!=5*j+1) return 5;
    #pragma omp interop destroy(b)
    #pragma omp interop init(targetsync:a,c)
    #pragma omp interop destroy(a,c)
    return a!=omp_interop_none || b!=omp_interop_none || c!=omp_interop_none || calls()!=8;
}
int main(void) {
    int rc=-1;
    #pragma omp parallel num_threads(2) shared(rc)
    #pragma omp single
    { rc=run(); }
    return rc;
}
END
cp cases.c cases.cpp
"$cc" -O2 -c audit.c -o audit.o
for lang in c cpp; do
    if [ "$lang" = c ]; then host=$cc; std=c17; else host=$cxx; std=c++20; fi
    for compiler in "$host" "$c"; do
        for opt in -O0 -O3; do
            "$compiler" -std="$std" "$opt" -fopenmp -c cases."$lang" -o cases.o
            nm -u cases.o | grep -q ' GOMP_interop$'
            "$host" -fopenmp -Wl,--wrap=GOMP_interop cases.o audit.o -o run
            ./run
        done
    done
    bad() {
        cat >bad."$lang" <<END
#include <omp.h>
void test(int n) {
    omp_interop_t a=omp_interop_none;
    const omp_interop_t b=omp_interop_none;
    #pragma omp interop $1
}
END
        if "$c" -std="$std" -fopenmp -c bad."$lang" -o bad.o 2>log; then
            echo "accepted invalid interop $1"; exit 1
        fi
        grep -q "$2" log || { cat log; exit 1; }
    }
    bad 'nowait' 'requires an action'
    bad 'init(target:a) depend(out:n)' 'requires targetsync'
    bad 'init(target,target:a)' 'distinct OpenMP interop types'
    bad 'init(prefer_type("hip"):a)' 'requires target'
    bad 'init(targetsync:a) use(a)' 'duplicate OpenMP interop variable'
    bad 'init(target:b)' 'expected OpenMP interop handle'
    bad 'destroy(b)' 'expected OpenMP interop handle'
    bad 'use(n)' 'expected OpenMP interop handle'
    bad 'use(a) device(3) device(4)' 'invalid OpenMP interop clause'
    bad 'use(a) nowait nowait' 'invalid OpenMP interop clause'
    bad 'use(a) device(1.5)' 'expected integral OpenMP'
    bad 'init(prefer_type(n),target:a)' 'integer constant'
done
echo 'native OpenMP interop passed'
