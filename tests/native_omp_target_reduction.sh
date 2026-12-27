#!/bin/sh
set -eu
c=$(realpath "$1")
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
cd "$d"
export OMP_DYNAMIC=false OMP_THREAD_LIMIT=4 OMP_NUM_THREADS=4 OMP_TARGET_OFFLOAD=DISABLED FTLC_NOCACHE=1
cc=${CC:-gcc}
host=${CXX:-g++}
cat > cases.cpp <<'EOF'
#include <omp.h>
static int targetin(void){
    int x=3,y=2;
    #pragma omp parallel num_threads(4)
    #pragma omp single
    #pragma omp taskgroup task_reduction(+:x,y)
    {
        #pragma omp target in_reduction(+:x)
        { x+=5; }
        #pragma omp task in_reduction(+:x,y)
        {x+=2; y+=1;}
        for(int i=0;i<16;i++) {
            #pragma omp target nowait in_reduction(+:x,y)
            { x+=i; y+=i*2; }
        }
    }
    return x!=130 || y!=243;
}
static int targetattrs(void){
    int x=17, y=42, z=18, a=31;
    #pragma omp parallel num_threads(4)
    #pragma omp single
    #pragma omp taskgroup task_reduction(max:x) task_reduction(min:y) task_reduction(+:z)
    {
        #pragma omp target in_reduction(max:x) in_reduction(min:y) firstprivate(a)
        { if (x<a) x=a; if(y>a)y=a; }
        #pragma omp target parallel num_threads(3) in_reduction(+:z) reduction(+:z)
        { z+=omp_get_thread_num()+1; }
        for(int k=0;k<100;k++) {
            #pragma omp target nowait in_reduction(+:z) firstprivate(k)
            { z+=k; }
        }
    }
    return x!=31 || y!=31 || z!=4974;
}
int main(void) { return targetin() || targetattrs(); }
EOF
cp cases.cpp cases.c
# The dependent target cannot run until the creator releases a producer
# after the construct. A serialized lowering trips the producer's deadline.
cat > async.cpp <<'EOF'
#include <omp.h>
int main(void){
    int x=4, launch=0, ran=0, token=0, seen=0;
    #pragma omp parallel num_threads(3) shared(x,launch,ran,token,seen)
    #pragma omp single
    #pragma omp taskgroup task_reduction(+:x)
    {
        #pragma omp task depend(out:token) shared(launch,token)
        {
           double end=omp_get_wtime()+2;
           while (!__atomic_load_n(&launch,2) && omp_get_wtime()<end) {}
           token=__atomic_load_n(&launch,2) ? 23 : -1;
        }
        #pragma omp target nowait depend(in:token) depend(out:ran) map(to:token) map(from:ran) in_reduction(+:x)
        { x+=token; ran=token+1; }
        __atomic_store_n(&launch,1,3);
        #pragma omp task depend(in:ran) shared(seen,ran)
        { seen=ran; }
    }
    return x!=27 || seen!=24 || ran!=24;
}
EOF
cp async.cpp async.c
for opt in -O0 -O3; do
    "$host" -fopenmp -std=c++23 "$opt" cases.cpp -o ref
    timeout 12 ./ref
    "$cc" -fopenmp -std=c17 "$opt" cases.c -o ref
    timeout 12 ./ref
    for t in cases async; do
        "$c" -fopenmp -fnative-cxx -std=c++23 "$opt" "$t.cpp" -o cpp
        timeout 12 ./cpp
        "$c" -fopenmp -std=c17 "$opt" "$t.c" -o ctest
        timeout 12 ./ctest
    done
done
for clause in 'private(x)' 'firstprivate(x)' 'map(tofrom:x)' 'in_reduction(*:x)'; do
    cat > bad.cpp <<EOF
void f(){
    int x=5;
    #pragma omp taskgroup task_reduction(+:x)
    {
        #pragma omp target in_reduction(+:x) $clause
        { x+=3; }
    }
}
EOF
    if "$host" -fopenmp -std=c++23 -c bad.cpp -o b.o >host.log 2>&1 ||
       "$c" -fopenmp -fnative-cxx -std=c++23 -c bad.cpp -o b.o >bad.log 2>&1; then
        echo "accepted conflicting target in_reduction $clause" >&2; exit 1
    fi
    grep -q 'error:' bad.log
done
