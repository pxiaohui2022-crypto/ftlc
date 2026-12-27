#!/bin/sh
# Both descriptor stride and every item's offset must preserve align().
# GCC 16's task-reduction registration currently ignores user allocators.
set -eu
ulimit -c 0
c=$(realpath "$1")
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
cd "$d"
export OMP_DYNAMIC=false OMP_NUM_THREADS=4 OMP_WAIT_POLICY=PASSIVE FTLC_NOCACHE=1
cat >group.c <<'END'
#include <omp.h>
static int run(void) {
 int s=0,z=0, a[64]={0}, b[64]={0};
 #pragma omp parallel num_threads(4)
 #pragma omp single
 {
   #pragma omp taskgroup task_reduction(+:s,z) allocate(align(128):s) allocate(align(256):z)
   {
      for(int i=0;i<64;++i) {
        #pragma omp task firstprivate(i) in_reduction(+:s,z) shared(a)
        { s+=i; z+=2*i; a[i]=(unsigned long)&s%128==0 && (unsigned long)&z%256==0; }
      }
   }
   int inner=0,outer=0;
   #pragma omp taskgroup task_reduction(+:outer) allocate(align(128):outer)
   {
     #pragma omp taskgroup task_reduction(+:inner) allocate(align(256):inner)
     {
       #pragma omp task in_reduction(+:inner,outer)
       {
         inner+=((unsigned long)&inner%256==0);
         outer+=((unsigned long)&outer%128==0);
       }
     }
   }
   if (inner!=1 || outer!=1) a[0]=0;
   #pragma omp taskloop grainsize(3) reduction(+:s,z) allocate(align(128):s,z) shared(b)
   for(int i=0;i<64;++i) {
        s+=2*i; z+=i; b[i]=(unsigned long)&s%128==0 && (unsigned long)&z%128==0;
   }
 }
 if (s!=63*32*3||z!=63*32*3) return 1;
 for(int i=0;i<64;++i) if (!a[i]||!b[i]) return 2;
 return 0;
}

int main(void) {
 for(int repeat=0;repeat<12;++repeat) if(run())return 1;
 int sum=0;
 #pragma omp parallel num_threads(4)
 #pragma omp single
 {
   #pragma omp taskgroup task_reduction(+:sum) allocate(align(128):sum)
   {
     #pragma omp task in_reduction(+:sum)
     {
       #pragma omp cancel taskgroup
       ++sum;
     }
   }
 }
 return sum!=(omp_get_cancellation()?0:1);
}
END
cp group.c group.cpp
for ext in c cpp; do
    for opt in -O0 -O3; do
        "$c" -fopenmp "$opt" "group.$ext" -o group
        for flag in true false; do
            OMP_CANCELLATION=$flag timeout 12s ./group
        done
    done
    cat >"bad.$ext" <<'END'
#include <omp.h>
void f(omp_allocator_handle_t h) {
    int x=1;
    #pragma omp taskgroup task_reduction(+:x) allocate(h:x)
    {}
}
END
    if "$c" -fopenmp -c "bad.$ext" -o bad.o 2>err; then exit 1; fi
    grep -q 'task reductions do not support an explicit allocator' err
done
echo 'native OpenMP task reduction alignment tests passed'
