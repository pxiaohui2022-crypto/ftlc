#!/bin/sh
# Check GNU map kinds on the initial device, including translated pointers.
set -eu
ulimit -c 0
c=$(realpath "$1")
cc=${CC:-gcc}
cxx=${CXX:-g++}
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
cd "$d"
unset RELOCATE
export OMP_TARGET_OFFLOAD=DISABLED OMP_DYNAMIC=false FTLC_NOCACHE=1

cat >driver.c <<'END'
#include <stdlib.h>
#include <string.h>
typedef void (*worker)(void*);
extern void __real_GOMP_target_ext(int,worker,unsigned long,void**,unsigned long*,unsigned short*,unsigned,void**,void**);
extern void __real_GOMP_target_data_ext(int,unsigned long,void**,unsigned long*,unsigned short*);
extern void __real_GOMP_target_update_ext(int,unsigned long,void**,unsigned long*,unsigned short*,unsigned,void**);
extern void __real_GOMP_target_enter_exit_data(int,unsigned long,void**,unsigned long*,unsigned short*,unsigned,void**);
static int calls;
static void *host[3];
static int alias[3][8];
static const unsigned long bytes[]={4,16,32};
int redirected(void){return getenv("RELOCATE")!=NULL;}
int complete(void){return calls==6;}
static int index_of(unsigned long size) {
    for (int i=0;i<3;++i) if (size==bytes[i]) return i;
    abort();
}
static void inspect(unsigned long n, void **ptr, unsigned long *size, unsigned short *kind) {
    // Expected GNU kinds include log2(alignof(int)) in their high byte.
    static const unsigned short codes[][3]={{515,515,515},{13,13,13},{518,663,531},
                                             {0,661,662},{0,518,0},{0,518,0}};
    unsigned seen=0,uses=0;
    if (calls>=6) return;
    if (!calls) for (unsigned long i=0;i<n;++i)
        if (size[i]) host[index_of(size[i])]=ptr[i];
    for (unsigned long i=0;i<n;++i) {
        if ((kind[i]&255)==12) continue; // FTLC closure snapshot
        int k=0;
        while (k<3 && ptr[i]!=(calls==1 && redirected() ? alias[k] : host[k])) ++k;
        if (k==3) abort();
        if (calls==0 && kind[i]==14 && !size[i]) { uses|=1u<<k; continue; }
        if (kind[i]!=codes[calls][k] || size[i]!=(calls==1 ? 0 : bytes[k])) abort();
        seen|=1u<<k;
    }
    if (!calls && uses!=7) abort();
    if (seen!=(calls<3 ? 7 : calls==3 ? 6 : 2)) abort();
    ++calls;
}
void __wrap_GOMP_target_ext(int dev,worker fn,unsigned long n,void **ptr,unsigned long *size,
                           unsigned short *kind,unsigned flags,void **dep,void **args) {
    inspect(n,ptr,size,kind);
    __real_GOMP_target_ext(dev,fn,n,ptr,size,kind,flags,dep,args);
    if (calls==2 && redirected() && (alias[0][0]!=13 || alias[1][0]!=6 || alias[2][0]!=3)) abort();
}
void __wrap_GOMP_target_data_ext(int dev,unsigned long n,void **ptr,unsigned long *size,unsigned short *kind) {
    inspect(n,ptr,size,kind);
    __real_GOMP_target_data_ext(dev,n,ptr,size,kind);
    // Inject translated addresses to check rebinding on CPU-only machines.
    if (redirected()) for (unsigned long i=0;i<n;++i) if (kind[i]==14)
        for (int k=0;k<3;++k) if (ptr[i]==host[k]) {
            memcpy(alias[k],host[k],bytes[k]);
            ptr[i]=alias[k];
            break;
        }
}
void __wrap_GOMP_target_update_ext(int dev,unsigned long n,void **ptr,unsigned long *size,unsigned short *kind,
                                  unsigned flags,void **dep) {
    if(calls!=3) abort();
    inspect(n,ptr,size,kind);
    __real_GOMP_target_update_ext(dev,n,ptr,size,kind,flags,dep);
}
void __wrap_GOMP_target_enter_exit_data(int dev,unsigned long n,void **ptr,unsigned long *size,unsigned short *kind,
                                       unsigned flags,void **dep) {
    if (calls!=((flags&2)?5:4)) abort();
    inspect(n,ptr,size,kind);
    __real_GOMP_target_enter_exit_data(dev,n,ptr,size,kind,flags,dep);
}
END
cat >device.c <<'END'
#ifdef __cplusplus
extern "C" {
#endif
int redirected(void);
int complete(void);
#ifdef __cplusplus
}
#endif
static int device(void) {
 int a[4]={1}, v[8]={2}, *p=v, k=3;
 #pragma omp target data map(tofrom:a,v,k) use_device_ptr(p) use_device_addr(a,k)
 {
    #pragma omp target is_device_ptr(p) has_device_addr(a,k) defaultmap(none)
    { ++p[0]; a[0]+=5; k+=10; p=0; }
    p=0;
 }
 int m=!redirected();
 if (p!=v || k!=3+10*m || a[0]!=1+5*m || v[0]!=2+m) return 1;
 #pragma omp target map(present,tofrom:k) map(always,present,tofrom:a) map(close,always,tofrom:v)
 { k++; ++a[0]; ++v[0]; }
 #pragma omp target update to(present:a) from(present:v)
 #pragma omp target enter data map(present,to:a)
 #pragma omp target exit data map(present,from:a)
 return !complete() || k!=4+10*m || a[0]!=2+5*m || v[0]!=3+m;
}
int global=4;
static int defaults(void) {
 int a[9]={3}, k=0, b=7, q=1;
 int *p=a;
 #pragma omp target defaultmap(none) map(tofrom:k,p[:4]) firstprivate(b)
 { k=p[0]+b; p=0; ++b; }
 if (k!=10 || !p || b!=7) return 1;
 #pragma omp target defaultmap(tofrom:scalar) defaultmap(firstprivate:aggregate) defaultmap(tofrom:pointer)
 { k+=3; ++a[0]; p=0; global=18; }
 if(k!=13 || a[0]!=3 || p || global!=18) return 2;
 #pragma omp target defaultmap(firstprivate:scalar) defaultmap(none:aggregate) map(tofrom:a)
 { k+=3; ++a[0]; ++global; }
 if(k!=13 || a[0]!=4 || global!=18) return 3;
 #pragma omp target defaultmap(none) private(q) map(tofrom:k)
 { q=11; k+=q;}
 return q!=1 || k!=24;
}
int main(void) {
    if (device()) return 1;
    return defaults();
}
END
cp device.c device.cpp
cat >owned.cpp <<'END'
#include <omp.h>
static int copies=0, live=0, dtors=0;
struct Item {
    int x;
    Item(int n) : x(n) { __atomic_add_fetch(&live,1,0); }
    Item(const Item& s) : x(s.x) { __atomic_add_fetch(&copies,1,0); __atomic_add_fetch(&live,1,0); }
    ~Item() { x=-999; __atomic_sub_fetch(&live,1,0); __atomic_add_fetch(&dtors,1,0); }
};
static __attribute__((noinline)) void submit(int *p,int *gate,int n) {
    Item x(n);
    #pragma omp target nowait depend(in:gate[0]) map(from:p[0:1]) firstprivate(x)
    { p[0]=++x.x; }
    x.x=-1;
}
int main() {
    {
        Item x(3);
        int res=0;
        #pragma omp target defaultmap(firstprivate:aggregate) map(from:res)
        { res=++x.x; }
        if (x.x!=3 || res!=4 || live!=1) return 1;
    }
    int gate=0,ok=0,ack=0,results[5]={};
    #pragma omp parallel num_threads(4)
    #pragma omp single
    {
        #pragma omp task depend(out:gate) shared(ok,ack)
        {
            double deadline=omp_get_wtime()+2;
            while (!__atomic_load_n(&ok,2) && omp_get_wtime()<deadline) {}
            if (__atomic_load_n(&ok,2)) ack=1;
            gate=1;
        }
        for(int i=0;i<5;++i) submit(&results[i],&gate,i*3);
        __atomic_store_n(&ok,1,3);
        #pragma omp taskwait
    }
    if (!gate || !ack) return 2;
    for (int i=0;i<5;++i) if (results[i]!=i*3+1) return 3;
    // OpenMP 5.2 5.4.4 leaves the number of copies on target unspecified.
    // Either implementation must destroy every object it constructed.
    if (live!=0 || dtors!=copies+6) return 4;
#ifdef CHECK_OWNED_WORKERS
    if (copies<6) return 5;
#endif
    return 0;
}
END
"$cc" -O2 -c driver.c -o driver.o
for ext in c cpp; do
    host=$cc
    std=-std=c17
    if [ "$ext" = cpp ]; then host=$cxx; std=-std=c++20; fi
    for opt in -O0 -O3; do
        for compiler in "$host" "$c"; do
            "$compiler" "$std" -fopenmp "$opt" -c "device.$ext" -o device.o
            "$host" -fopenmp -Wl,--wrap=GOMP_target_ext,--wrap=GOMP_target_data_ext \
                -Wl,--wrap=GOMP_target_update_ext,--wrap=GOMP_target_enter_exit_data device.o driver.o -o check
            timeout 10s ./check
            RELOCATE=1 timeout 10s ./check
        done
    done
    if [ "$ext" = cpp ]; then
        for opt in -O0 -O3; do
            "$cxx" "$std" -fopenmp "$opt" owned.cpp -o host
            timeout 10s ./host
            "$c" "$std" -fopenmp "$opt" -DCHECK_OWNED_WORKERS owned.cpp -o owned
            timeout 10s ./owned
        done
    fi
    reject() {
        cat >"bad.$ext" <<END
void bad(int *p) {
    int x=2;
    #pragma omp target $1
    { ++x; }
}
END
        if "$c" "$std" -fopenmp -c "bad.$ext" -o bad.o 2>err; then exit 1; fi
        grep -Fq "$2" err || { cat err; exit 1; }
    }
    reject 'defaultmap(none)' 'not specified in OpenMP target'
    reject 'defaultmap(tofrom:scalar) defaultmap(none)' 'repeated OpenMP defaultmap category'
    reject 'defaultmap(firstprivate:allocatable)' 'invalid OpenMP defaultmap category'
    reject 'is_device_ptr(x)' 'expected an OpenMP device pointer'
    reject 'has_device_addr(x) map(tofrom:x)' 'conflicting OpenMP target'
    reject 'map(present,present,to:x)' 'repeated OpenMP map modifier'
done
echo 'native C and C++ target data address and defaultmap tests passed'
