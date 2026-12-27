#!/bin/sh
# Genuine C parsing, split GNU/FTLC links and host OpenMP ABI.
set -eu
ulimit -c 0
c=$(realpath "$1")
host=${CC:-gcc}
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
cd "$d"
export OMP_NUM_THREADS=4 OMP_DYNAMIC=false OMP_WAIT_POLICY=passive FTLC_NOCACHE=1
cat >kernel.c <<'EOF'
#include <omp.h>
#ifdef __cplusplus
#error C sources must keep their C semantics
#endif
#define OMP(x) _Pragma(#x)
int workers(int count, void *storage) {
    int *restrict class = storage;
    int mask=0, sum=0, n=2;
    omp_lock_t lock;
    omp_init_lock(&lock);
    OMP(omp parallel for num_threads(2*n) schedule(static,1) reduction(+:sum))
    for (int i=0;i<count;++i) {
        int id=omp_get_thread_num();
        class[i]=id;
        omp_set_lock(&lock);
        mask|=1<<id;
        omp_unset_lock(&lock);
        sum+=i+1;
    }
    omp_destroy_lock(&lock);
    return mask==15 ? sum : -1;
}
int ranges(void) {
    int n=30, chunk=2, hits[30]={0}, x=10, last=0;
    long long sum=0;
    double lo=100, hi=-100;
    #pragma omp parallel for if(n>15) num_threads(4) schedule(dynamic,chunk) \
        reduction(+:sum) reduction(min:lo) reduction(max:hi) firstprivate(x) \
        lastprivate(last) default(none) shared(hits,n,chunk)
    for (int i=n-1;i>=0;i-=2) {
        ++hits[i];
        sum+=x+i;
        if (i<lo) lo=i;
        if (i>hi) hi=i;
        last=3*i;
    }
    for (int i=0;i<n;++i) if (hits[i]!=i%2) return 1;
    return sum!=375 || lo!=1 || hi!=29 || last!=3 || x!=10;
}
int sync_team(void) {
    int a[35]={0}, total=0, bits=0, order=0;
    #pragma omp parallel num_threads(4) reduction(+:total)
    {
        int v=0;
        #pragma omp for collapse(2) schedule(guided,1)
        for (int i=0;i<5;++i)
            for (int j=0;j<7;++j) ++a[7*i+j];
        #pragma omp single copyprivate(v)
        { v=23; }
        total+=v;
        #pragma omp barrier
        #pragma omp critical
        { bits|=1<<omp_get_thread_num(); }
        #pragma omp for ordered schedule(runtime)
        for (int i=0;i<10;++i) {
            #pragma omp ordered
            { order=10*order+i; }
        }
    }
    for (int i=0;i<35;++i) if (a[i]!=1) return 1;
    return bits!=15 || total!=92 || order!=123456789;
}
int parts(void) {
    int a=0,b=0,c=0,s=0,k=2;
    #pragma omp parallel sections num_threads(4) firstprivate(k) reduction(+:s)
    {
        #pragma omp section
        { a=2; s+=k*a; }
        #pragma omp section
        { b=3; s+=k*b; }
        #pragma omp section
        { c=4; s+=k*c; }
    }
    return a!=2 || b!=3 || c!=4 || s!=18 || k!=2;
}
EOF
cat >main.c <<'EOF'
#include <omp.h>
#include <stdio.h>
int workers(int, void*);
int ranges(void), sync_team(void), parts(void);
int main(void) {
    int hits[100]={0};
    int sum=workers(100,hits);
    for (int i=0;i<100;++i) if (hits[i]!=i%4) return 1;
    if (sum!=5050 || ranges() || sync_team() || parts()) return 2;
    #pragma omp parallel num_threads(4)
    {
        #pragma omp critical
        { printf("worker %d sum %d\n",omp_get_thread_num(),sum); }
    }
    return 0;
}
EOF
check() {
    timeout 12s "$1" >actual
    sort actual >sorted
    cmp expected sorted
}
for n in 0 1 2 3; do echo "worker $n sum 5050"; done >expected
for o in -O0 -O3; do
    "$host" -std=c17 -fopenmp "$o" -c kernel.c main.c
    "$host" -fopenmp kernel.o main.o -o ref
    check ./ref
    "$c" -std=c17 -fopenmp "$o" -c kernel.c -o kernel.ftl.o
    nm -u kernel.ftl.o >symbols
    for name in GOMP_parallel GOMP_loop_ull_dynamic_start GOMP_loop_ull_guided_start \
                GOMP_loop_ull_ordered_runtime_start GOMP_sections_start omp_set_lock; do
        grep -q " U $name$" symbols
    done
    "$host" -fopenmp kernel.ftl.o main.o -o mixed
    check ./mixed
    "$c" -std=c17 -fopenmp "$o" main.c kernel.o -o reverse
    check ./reverse
    "$c" -std=c17 "$o" main.c kernel.c -fopenmp -o all
    check ./all
done

cat >simd.c <<'EOF'
int main(void) {
    int sum=0;
    #pragma omp parallel for simd num_threads(4) reduction(+:sum) simdlen(4)
    for (int i=0;i<100;i++) sum+=i;
    return sum!=4950;
}
EOF
"$c" -std=c17 -fopenmp-simd -O3 simd.c -o simd
./simd
if readelf -d simd | grep -q libgomp; then exit 1; fi

cat >event.c <<'EOF'
#include <omp.h>
_Static_assert(__builtin_types_compatible_p(omp_event_handle_t,unsigned long),"event ABI");
void fulfill(omp_event_handle_t handle) {
    #pragma omp parallel num_threads(2)
    { if (!omp_get_thread_num()) omp_fulfill_event(handle); }
}
EOF
cat >event.cpp <<'EOF'
#include <omp.h>
static_assert(__is_same(__underlying_type(omp_event_handle_t), unsigned long));
static_assert(noexcept(omp_fulfill_event(omp_event_handle_t{})));
extern "C" void fulfill(omp_event_handle_t handle) {
    #pragma omp parallel num_threads(2)
    { if (!omp_get_thread_num()) omp_fulfill_event(handle); }
}
EOF
cat >detach.c <<'EOF'
#include <omp.h>
void fulfill(omp_event_handle_t);
int main(void) {
    omp_event_handle_t handle;
    int done=0;
    #pragma omp parallel num_threads(2)
    #pragma omp single
    {
        #pragma omp task detach(handle) shared(done)
        { done=42; fulfill(handle); }
        #pragma omp taskwait
    }
    return done!=42;
}
EOF
"$host" -fopenmp -O3 -c detach.c
for src in event.c event.cpp; do
    "$c" -fopenmp -O3 -c "$src" -o event.o
    nm -u event.o | grep -q ' U omp_fulfill_event$'
    "$host" -fopenmp event.o detach.o -o detach
    timeout 10s ./detach
done

reject() {
    printf 'extern void escape(int);\nint work(void) {\n#pragma omp %s\n%s\nreturn 0;\n}\n' "$1" "$2" >bad.c
    if "$c" -std=c17 -fopenmp -c bad.c -o bad.o 2>err; then exit 1; fi
    grep -q "$3" err
}
# A separately compiled function is callable. Its exception boundary is
# checked by native_omp_virtual.sh using a throwing C-linkage definition.
cat >foreign.c <<'EOF'
extern void escape(int);
void work(void) {
    #pragma omp parallel num_threads(3)
    { escape(2); }
}
EOF
cat >record.c <<'EOF'
extern void work(void);
static int sum;
void escape(int v) {
    #pragma omp atomic update
    sum+=v;
}
int main(void) { work(); return sum!=6; }
EOF
"$host" -fopenmp -c record.c -o record.o
"$c" -std=c17 -fopenmp foreign.c record.o -o foreign
./foreign
reject 'parallel' '{ return 2; }' 'control flow'
reject 'parallel num_threads(1.5)' '{}' 'integral OpenMP thread count'
reject 'parallel for' 'for(double i=0; i<5; ++i) {}' 'integral OpenMP'
reject 'parallel for schedule(dynamic,0)' 'for(int i=0;i<2;++i){}' 'chunk'
if command -v cmake >/dev/null && command -v ninja >/dev/null; then
    cat >CMakeLists.txt <<'EOF'
cmake_minimum_required(VERSION 3.16)
project(OpenMPDriver LANGUAGES C)
find_package(OpenMP REQUIRED COMPONENTS C)
add_executable(program main.c kernel.c)
target_link_libraries(program PRIVATE OpenMP::OpenMP_C)
EOF
    cmake -S . -B build -G Ninja -DCMAKE_C_COMPILER="$c" -DCMAKE_BUILD_TYPE=Release
    cmake --build build -j 1
    check ./build/program
fi
echo 'native C OpenMP tests passed'
