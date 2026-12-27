#!/bin/sh
# Check libgomp task-modified reductions across parallel/worksharing regions.
set -eu
c=$(realpath "$1")
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
cd "$d"
export OMP_DYNAMIC=false OMP_NUM_THREADS=4 OMP_THREAD_LIMIT=4 OMP_SCHEDULE=dynamic,3 FTLC_NOCACHE=1
host=${CXX:-g++}
cc=${CC:-gcc}
cat > tasks.cpp <<'EOF'
#include <omp.h>

static int mix(void){
    int sl=0;
    for (int n=1;n<=4;++n) {
        int sum=11, high=-3, low=130, bits=0, normal=5, prod=3;
        double half=0.5;
        #pragma omp parallel num_threads(n) default(none) reduction(task,+:sum,half) reduction(task,max:high) reduction(task,min:low) reduction(task,|:bits) reduction(task,*:prod) reduction(+:normal)
        {
            ++normal;
            ++sum;
            #pragma omp single
            {
                for(int j=0;j<101;++j) {
                    #pragma omp task in_reduction(+:sum,half) in_reduction(max:high) in_reduction(min:low) in_reduction(|:bits) in_reduction(*:prod) firstprivate(j)
                    {
                        sum+=j;
                        half+=0.5*j;
                        bits|=1<<(j%4);
                        if (j>high) high=j;
                        if (j<low) low=j;
                        if (j<4) prod*=2;
                    }
                }
            }
        }
        if(sum!=5061+n || high!=100 || low!=0 || bits!=15 || normal!=5+n || prod!=48 || half!=2525.5) return 11;
        #pragma omp parallel masked num_threads(n) default(firstprivate) reduction(task,+:sl)
        {
            #pragma omp taskloop in_reduction(+:sl) grainsize(7)
            for(int j=0;j<42;++j) sl+=j;
        }
        if(sl!=n*861) return 12;
    }
    return 0;
}

static int groups(void){
    int total=2, mx=-9;
    for(int k=0;k<10;++k){
        #pragma omp parallel num_threads(4) default(none) shared(total,mx)
        {
            #pragma omp scope reduction(task,+:total) reduction(task,max:mx)
            {
                int id=omp_get_thread_num();
                total+=3;
                #pragma omp task firstprivate(id) in_reduction(+:total) in_reduction(max:mx)
                {
                    total+=1;
                    if (id>mx) mx=id;
                    #pragma omp task in_reduction(+:total)
                    { total+=10; }
                }
            }
            #pragma omp sections reduction(task,+:total)
            {
                #pragma omp section
                { total+=5; }
                #pragma omp section
                {
                    #pragma omp task in_reduction(+:total)
                    { total+=8; }
                }
            }
        }
        if(total!=2+(k+1)*69 || mx!=3) return 2;
    }
    return 0;
}

static int loop(void) {
    int total=7, last=-1, x=2;
    #pragma omp parallel for schedule(dynamic,2) num_threads(4) default(none) lastprivate(last) reduction(task,+:total) firstprivate(x)
    for (int i=0;i<63;++i) {
        last=i;
        total+=x;
        #pragma omp task in_reduction(+:total) firstprivate(i)
        { total+=i; }
    }
    if (total!=2086 || last!=62) return 1;
    #pragma omp parallel if(0) num_threads(4) reduction(task,+:total)
    {
        #pragma omp task in_reduction(+:total)
        { total+=7; }
    }
    return total!=2093;
}

static int sections(void) {
    int sum=3;
    #pragma omp parallel sections num_threads(4) reduction(task,+:sum)
    {
        #pragma omp section
        {
        sum++;
        #pragma omp task in_reduction(+:sum)
        { sum+=2; }
        }
        #pragma omp section
        {sum+=12;}
    }
    return sum!=18;
}

static int schedules(void) {
    int total=0, seen=0;
    #pragma omp parallel num_threads(4) default(none) shared(total,seen)
    {
EOF
for schedule in '' 'schedule(static,1)' 'schedule(static,7)' 'schedule(dynamic,5)' 'schedule(guided,2)' \
    'schedule(runtime)' 'schedule(auto)' 'schedule(nonmonotonic:dynamic,2)'; do
    cat >> tasks.cpp <<EOF
        #pragma omp for reduction(task,+:total) $schedule
        for(int i=0;i<37;++i){
            total++;
            #pragma omp task firstprivate(i) in_reduction(+:total)
            { total+=i; }
        }
EOF
done
cat >> tasks.cpp <<'EOF'
        #pragma omp for ordered schedule(dynamic,1) reduction(task,+:total)
        for(int i=0;i<37;++i){
            #pragma omp ordered
            { seen+=seen==i; }
            total++;
            #pragma omp task firstprivate(i) in_reduction(+:total)
            { total+=i; }
        }
    }
    return total!=9*703 || seen!=37;
}
int main(void) {
    return mix() || groups() || loop() || sections() || schedules();
}
EOF
cp tasks.cpp tasks.c
for opt in -O0 -O3; do
    "$host" -fopenmp -std=c++23 "$opt" tasks.cpp -o reference
    "$c" --native-link -fopenmp -std=c++23 "$opt" tasks.cpp -o run
    timeout 15 ./reference
    timeout 15 ./run
    "$cc" -fopenmp -std=c17 "$opt" tasks.c -o reference
    "$c" -fopenmp -std=c17 "$opt" -c tasks.c -o tasks.o
    nm -u tasks.o >symbols
    for name in GOMP_parallel_reductions GOMP_task_reduction_remap GOMP_scope_start GOMP_sections2_start \
        GOMP_workshare_task_reduction_unregister GOMP_loop_ull_start GOMP_loop_ull_ordered_start; do
        grep -qw "$name" symbols
    done
    "$cc" -fopenmp tasks.o -o mixed
    timeout 15 ./reference
    timeout 15 ./mixed
done
for directive in 'scope nowait' 'sections nowait' 'for simd' 'parallel loop'; do
    cat > bad.cpp <<EOF
extern "C" void f(void){
    static int n;
    #pragma omp $directive reduction(task,+:n)
    { for(int i=0;i<4;i++) ++n; }
}
EOF
    case "$directive" in
        'for simd'|'parallel loop') sed -i 's/{ for(int/for(int/;s/++n; }/++n;/' bad.cpp ;;
    esac
    if "$host" -std=c++23 -fopenmp -c bad.cpp -o bad.o 2>gcc.err; then exit 1; fi
    if "$c" --native-object -std=c++23 -fopenmp bad.cpp -o bad.o 2>err; then exit 1; fi
    grep -q 'OpenMP task reduction' err
done
echo 'native OpenMP task-modified reduction tests passed'
