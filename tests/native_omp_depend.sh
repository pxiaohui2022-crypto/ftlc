#!/bin/sh
set -eu
c=$(realpath "$1")
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
cd "$d"
export OMP_DYNAMIC=false OMP_THREAD_LIMIT=4 OMP_TARGET_OFFLOAD=DISABLED FTLC_NOCACHE=1
host=${CXX:-g++}
cc=${CC:-gcc}
cat > cases.cpp <<'EOF'
#include <omp.h>
static int deps(void){
    int a[128]={0}, b[12]={0}, got[12]={0};
    omp_depend_t obj1, obj2;
    #pragma omp depobj(obj1) depend(out:b[0])
    #pragma omp depobj(obj2) depend(in:b[0])
    #pragma omp parallel num_threads(4)
    #pragma omp single
    {
        #pragma omp task depend(depobj:obj1) shared(b)
        { b[0]=156; }
        #pragma omp task depend(depobj:obj2) depend(out:got[0]) shared(b,got)
        { got[0]=b[0]; }
        #pragma omp taskwait depend(in:got[0])
        #pragma omp depobj(obj1) update(inout)
        #pragma omp task depend(depobj:obj1) shared(b)
        { b[0]+=3; }
        #pragma omp taskwait depend(depobj:obj2)
        got[1]=b[0];
        for(int i=0;i<128;i++) {
            #pragma omp task depend(out:a[i]) affinity(a[i:1]) shared(a)
            { a[i]=i+1; }
        }
        #pragma omp task depend(iterator(i=0:128),in:a[i]) depend(out:got[2]) shared(a,got)
        { for(int j=0;j<128;j++) got[2]+=a[j]; }
        #pragma omp task depend(iterator(long j=127:1:-2),in:a[j]) depend(out:got[3]) shared(a,got)
        { for(int j=127;j>1;j-=2) got[3]+=a[j]; }
        #pragma omp task depend(iterator(int k=0:4, int m=5:1:-1),in:a[8*k+m]) depend(out:got[4]) shared(a,got)
        { for(int k=0;k<4;k++) for(int m=5;m>1;m--) got[4]+=a[8*k+m]; }
        #pragma omp task depend(iterator(it=0:0),in:a[it]) depend(out:got[5]) shared(got)
        { got[5]=9; }
        #pragma omp taskwait depend(iterator(i=2:6),in:got[i])
    }
    #pragma omp depobj(obj1) destroy
    #pragma omp depobj(obj2) destroy
    return got[0]!=156 || got[1]!=159 || got[2]!=8256 || got[3]!=4158 || got[4]!=264 || got[5]!=9;
}
static int ptrs(void) {
    int a[6]={0,0,0,0,0,0}, ok=0;
    #pragma omp parallel num_threads(3)
    #pragma omp single
    {
        #pragma omp task depend(iterator(int* p=a:a+6),out:*p) affinity(iterator(i=0:6):a[i]) shared(a)
        { for(int i=0;i<6;++i)a[i]=i+3; }
        #pragma omp task depend(iterator(i=5:-1:-1),in:a[i]) shared(ok,a)
        { ok=a[1]+a[4]; }
        #pragma omp taskwait
    }
    return ok!=11;
}
static int all_memory(void) {
    int ready=0, seen=0, result=0;
    #pragma omp parallel num_threads(4)
    #pragma omp single
    {
        #pragma omp task depend(out:ready) shared(ready)
        {
            double end=omp_get_wtime()+0.01;
            while(omp_get_wtime()<end) {}
            #pragma omp atomic write
            ready=51;
        }
        #pragma omp task depend(iterator(i=0:17),inout:omp_all_memory) shared(ready,seen)
        {
            #pragma omp atomic read
            seen=ready;
        }
        #pragma omp task depend(in:result) shared(seen,result)
        {
            result=seen;
        }
    }
    return result!=51;
}
static void run(int *p) {
    int sum=5;
    #pragma omp taskgroup task_reduction(+:sum)
    {
        #pragma omp task in_reduction(+:sum)
        { sum+=22; }
        #pragma omp taskloop in_reduction(+:sum) nogroup
        for (int i=0;i<17;i++) sum+=i;
    }
    *p=sum;
}
static int orphan(void){
    int a=0,b=0;
    run(&a);
    #pragma omp parallel num_threads(3)
    #pragma omp single
    run(&b);
    return a!=163 || b!=163;
}
static int target(void) {
    int sum=5;
    #pragma omp target parallel num_threads(3) reduction(task,+:sum) map(tofrom:sum)
    {
        #pragma omp single
        for(int j=0;j<20;++j) {
            #pragma omp task in_reduction(+:sum)
            { sum+=j; }
        }
    }
    return sum!=195;
}
int main(void){
    return deps() || ptrs() || all_memory() || orphan() || target();
}
EOF
cp cases.cpp cases.c
cat > produce.cpp <<'EOF'
#include <omp.h>
void make(omp_depend_t *obj, int *p){
    #pragma omp depobj(*obj) depend(out:*p)
}
EOF
cat > use.cpp <<'EOF'
#include <omp.h>
void make(omp_depend_t*,int*);
int main(){
    omp_depend_t d;
    int x=0,got=0,y=2;
    make(&d,&x);
    #pragma omp parallel num_threads(4)
    #pragma omp single
    {
        #pragma omp task depend(depobj:d) shared(x)
        { x=22; }
        #pragma omp task depend(in:(y>0 ? x:y)) shared(got,x)
        { got=x; }
        #pragma omp taskwait
    }
    #pragma omp depobj(d) destroy
    return x!=22 || got!=22;
}
EOF
for opt in -O0 -O3; do
    "$host" -std=c++23 -fopenmp "$opt" cases.cpp -o ref
    timeout 15 ./ref
    "$cc" -std=c17 -fopenmp "$opt" cases.c -o ref
    timeout 15 ./ref
    "$c" -fnative-cxx -std=c++23 -fopenmp "$opt" cases.cpp -o run
    timeout 15 ./run
    "$c" -std=c17 -fopenmp "$opt" cases.c -o run
    timeout 15 ./run
    for unit in produce use; do
        "$host" -std=c++23 -fopenmp "$opt" -c "$unit.cpp" -o "$unit.g.o"
        "$c" -std=c++23 -fopenmp -fnative-cxx "$opt" -c "$unit.cpp" -o "$unit.f.o"
    done
    "$host" -fopenmp produce.g.o use.f.o -o mixed
    timeout 15 ./mixed
    "$host" -fopenmp produce.f.o use.g.o -o mixed
    timeout 15 ./mixed
done
for text in 'task affinity(x+1)' 'task affinity(unknown)' \
    'task depend(iterator(i=0:10:0),in:a[i])' \
    'task depend(iterator(i=0:1,i=0:2),in:a[i])' \
    'task depend(iterator(i=0:1,j=i:2),in:a[j])' \
    'task depend(in:a[0:0])' 'task depend(depobj:x)' \
    'depobj(d) depend(out:x,a[1])' 'depobj(d) update(depobj)' \
    'taskwait depend(mutexinoutset:x)'; do
    printf '#include <omp.h>\nvoid f(){int x=0,a[12]={};omp_depend_t d;\n#pragma omp %s\n{}\n}\n' "$text" > bad.cpp
    if "$host" -std=c++23 -fopenmp -c bad.cpp -o bad.o >host.log 2>&1 ||
       "$c" -std=c++23 -fopenmp -fnative-cxx -c bad.cpp -o bad.o >bad.log 2>&1; then
        echo "accepted invalid OpenMP $text" >&2; exit 1
    fi
    grep -q 'error:' bad.log
done
