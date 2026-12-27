#!/bin/sh
set -eu
c=$(realpath "$1")
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
cd "$d"
export OMP_DYNAMIC=false OMP_NUM_THREADS=4 OMP_THREAD_LIMIT=4 FTLC_NOCACHE=1
cat > tasks.cpp <<'EOF'
#include <omp.h>
static int graph(void){
    int s=0, y=0, starts=0,id=0,reset=0,test=0,ack=0,done=0;
    #pragma omp parallel num_threads(4)
    #pragma omp single
    {
        for(int i=0;i<15;++i) {
            #pragma omp taskgraph if(taskgraph:++test%2) graph_id(++id) graph_reset(++reset%2)
            {
                ++starts;
                #pragma omp task shared(y) depend(out:y)
                { y=2*i+1; }
                #pragma omp task shared(y,s) depend(in:y)
                { s+=y; }
            }
            if (s!=(i+1)*(i+1)) s=-10000;
        }
        #pragma omp taskgraph nogroup
        {
            #pragma omp task shared(ack,done)
            {
                double stop=omp_get_wtime()+2;
                while(!__atomic_load_n(&ack,2) && omp_get_wtime()<stop){}
                done=__atomic_load_n(&ack,2);
            }
        }
        __atomic_store_n(&ack,1,3);
        #pragma omp taskwait
    }
    return s!=225 || starts!=15 || id!=15 || reset!=15 || test!=15 || !done;
}
static int level(int n) {
    if (omp_is_free_agent() || omp_ancestor_is_free_agent(-1) || omp_ancestor_is_free_agent(omp_get_level()+1)) return -20;
    for(int k=0;k<=omp_get_level();k++) if (omp_ancestor_is_free_agent(k)) return -21;
    if(n<2) return n;
    int a=0,b=0;
    #pragma omp task shared(a) threadset(omp_pool)
    { a=level(n-1); }
    #pragma omp task shared(b) threadset(task:omp_team)
    { b=level(n-2); }
    #pragma omp taskwait
    return a+b;
}
static int t6(void){
    int x=0,y=0,z=0,got=0,ok=0,t=0;
    #pragma omp parallel num_threads(4) shared(x,y,z,got,ok,t)
    #pragma omp single
    {
        ok=level(8)==21;
        #pragma omp task shared(x) depend(out:x)
        { x=17; }
        #pragma omp task transparent(omp_import) shared(x,y)
        {
            #pragma omp task depend(in:x) shared(y,x)
            { y=x+2; }
        }
        #pragma omp task transparent(omp_export) shared(z)
        {
            #pragma omp task depend(out:z) shared(z)
            { z=31; }
        }
        omp_impex_t mode=omp_impex;
        #pragma omp task transparent(mode) shared(z)
        {
            #pragma omp task depend(inout:z) shared(z)
            { z*=3; }
        }
        #pragma omp task shared(z,got) depend(in:z)
        { got=z; }
        #pragma omp taskloop threadset(omp_pool) reduction(+:t)
        for(int i=0;i<11;++i) t+=i;
    }
    return !ok || x!=17 || y!=19 || z!=93 || got!=93 || t!=55;
}
static int chain(void) {
    int a=0, ok=0;
    #pragma omp parallel num_threads(4)
    #pragma omp single
    {
        for (int k=0; k<80; ++k) {
            #pragma omp task transparent shared(a)
            {
                #pragma omp task depend(inout:a) shared(a)
                { ++a; }
            }
        }
        #pragma omp taskwait depend(in:a)
        ok=a==80;
    }
    return !ok;
}
int main(void) { return t6() || graph() || chain(); }
EOF
cp tasks.cpp tasks.c
for opt in -O0 -O3; do
    "$c" -fopenmp -std=c++23 -fnative-cxx "$opt" tasks.cpp -o cpp
    "$c" -fopenmp -std=c17 "$opt" tasks.c -o ctest
    for exe in cpp ctest; do
        timeout 12 "./$exe"
        timeout 12 "./$exe"
    done
done
for clause in 'task threadset(unknown)' 'task threadset(omp_team) threadset(omp_pool)' \
    'task transparent transparent' 'task transparent(42)' \
    'taskgraph graph_id(0.5)' 'taskgraph graph_id(2) graph_id(4)' 'taskgraph if()'; do
    printf '#include <omp.h>\nvoid bad(){\n#pragma omp %s\n{}\n}\n' "$clause" > bad.cpp
    if "$c" -fopenmp -std=c++23 -fnative-cxx -c bad.cpp -o b.o >bad.log 2>&1; then
        echo "accepted invalid OpenMP $clause" >&2; exit 1
    fi
    grep -q 'error:' bad.log
done
# A dynamic child index cannot be evaluated at the parent encounter.
cat > compound.cpp <<'EOF'
#include <omp.h>
int a[8];
void bad(int n) {
    #pragma omp task transparent shared(a)
    {
        #pragma omp task depend(out:a[n])
        { a[n]=1; }
    }
}
EOF
if "$c" -fopenmp -std=c++23 -fnative-cxx -c compound.cpp -o b.o >bad.log 2>&1; then
    echo "unsupported dynamic transparent locator accepted" >&2; exit 1
fi
grep -q 'OpenMP transparent' bad.log
