#!/bin/sh
set -eu
c=$(realpath "$1")
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
cd "$d"
export OMP_DYNAMIC=false OMP_NUM_THREADS=4 OMP_THREAD_LIMIT=4 FTLC_NOCACHE=1
host=${CXX:-g++}
cc=${CC:-gcc}
cat >cases.cpp <<'EOF'
#include <omp.h>
static int cforward(void) {
    for(int round=0; round<25; ++round) {
        int x=91,y=82,z=73,k=-11,shadow=222;
        int v[401]={0};
        int *p=v+1;
        #pragma omp parallel for num_threads(4) default(none) shared(v) schedule(dynamic,3) lastprivate(conditional:x,y,z,shadow,p) lastprivate(k)
        for (k=2;k<=400;k+=2) {
            if (k%14==0) x=k;
            if (k%26==0) y=3*k;
            if (k%58==0) p=v+k;
            if (!k) z=k;
            { int shadow=0; shadow+=k; v[k]=shadow; }
        }
        if(x!=392 || y!=1170 || z!=73 || shadow!=222 || k!=402 || p!=v+348) return 1;
        #pragma omp parallel num_threads(4) default(none) shared(x,y,z)
        {
            #pragma omp for schedule(static,1) lastprivate(conditional:x,y,z)
            for(int i=0;i<17;++i){
                if(i%3==1) { x=i; continue; }
                if(i%7==0) y=i;
            }
            #pragma omp for schedule(guided,2) lastprivate(conditional:z) nowait
            for(int i=0;i<45;++i) if(i%5==0) z=i;
        }
        if(x!=16 || y!=14 || z!=40) return 2;
    }
    return 0;
}
static int cfirstused(void) {
    int x=4,y=5,z=6;
    #pragma omp parallel for num_threads(4) firstprivate(x,y,z) lastprivate(conditional:x,y,z) schedule(static,1)
    for(int i=0;i<4;++i){
        if(i==1) ++x;
        if(i==0) y+=10;
        if(i<0) z++;
    }
    if(x!=5 || y!=15 || z!=6) return 5;
    #pragma omp simd lastprivate(conditional:x,y)
    for(int i=0;i<60;++i) {
        if(i%7==0) x=i;
        if(i==15) y=i;
    }
    if(x!=56 || y!=15) return 6;
    #pragma omp parallel for simd num_threads(4) collapse(2) lastprivate(conditional:x,y)
    for(int i=0;i<10;++i) for(int j=9;j>=0;--j){
        if((i+j)%4==0) x=i*10+j;
        if((i+j)%3==0) y=i*10+j;
    }
    return x!=93 || y!=90;
}
static int csections(void) {
    int x=1,y=2,z=77,last=-1;
    for(int round=0;round<19;++round){
        #pragma omp parallel sections num_threads(3) default(none) shared(round) lastprivate(conditional:x,y,z) lastprivate(last)
        {
            x=7; y=8;
            #pragma omp section
            if (round%2) x=11;
            #pragma omp section
            { if (round%3) y=19; last=5; }
        }
        if(x!=(round%2 ? 11 : 7) || y!=(round%3 ? 19 : 8) || z!=77 || last!=5) return 3;
        int sum=10;
        #pragma omp parallel num_threads(4) shared(x,y,z,sum)
        {
            #pragma omp sections lastprivate(conditional:x,y,z) reduction(task,+:sum)
            {
                #pragma omp section
                { x=23; sum+=7; }
                #pragma omp section
                {
                    #pragma omp task in_reduction(+:sum)
                    { sum+=13; }
                    y=24;
                }
            }
        }
        if(x!=23 || y!=24 || z!=77 || sum!=30) return 4;
    }
    return 0;
}
static int cwork(void) {
    long x=5, n=149;
    int y=42,a=0;
    #pragma omp parallel num_threads(4) shared(x,n,y,a)
    {
        #pragma omp for schedule(dynamic,3) reduction(task,+:a) lastprivate(conditional:x,y)
        for(long i=0;i<n;i++) {
            if(i%9==1) x=i;
            if(i==14) y=2;
            #pragma omp task in_reduction(+:a)
            { a+=3; }
        }
        #pragma omp for ordered schedule(guided,2) lastprivate(conditional:y)
        for(int i=0;i<43;i++){
            #pragma omp ordered
            { if(i%12==1) y=i; }
        }
    }
    return x!=145 || y!=37 || a!=447;
}
static int cnowait(void) {
    int ack=0, ok=0, x=13;
    #pragma omp parallel num_threads(2) default(none) shared(ack,ok,x)
    {
        #pragma omp for nowait schedule(static,1) lastprivate(conditional:x)
        for(int i=0;i<2;i++) {
            if(!i) {
                double until=omp_get_wtime()+3;
                while(!__atomic_load_n(&ack,2) && omp_get_wtime()<until) {}
                ok=__atomic_load_n(&ack,2);
            }
            x=i+20;
        }
        if(omp_get_thread_num()) __atomic_store_n(&ack,1,3);
    }
    return !ok || x!=21;
}
#ifdef __cplusplus
template<class T> static int run(T &x) {
    #pragma omp parallel for num_threads(3) lastprivate(conditional:x)
    for(int i=0;i<12;i++) if(i%2==0)x=T(i);
    return x!=10;
}
static int refs() {
    double x=7; int y=33;
    return run(x) || run(y);
}
#endif
int main(void) {
#ifdef __cplusplus
    if(refs()) return 9;
#endif
    return cforward() || cfirstused() || csections() || cwork() || cnowait();
}
EOF
cp cases.cpp cases.c
# Check decreasing induction and SIMD with no writes directly against
# the sequential result (OpenMP 5.2, 5.4.5).
cat >reverse.cpp <<'EOF'
#include <omp.h>
static int alignment(void) {
    int x=1,e=0;
    #pragma omp parallel for num_threads(4) schedule(static,1) firstprivate(x) lastprivate(conditional:x) allocate(align(128):x) reduction(+:e)
    for(int i=0;i<12;i++) {
        if((unsigned long)&x%128!=0) ++e;
        if(i==6) x=23;
    }
    return x!=23 || e;
}
int main(void) {
    if (alignment()) return 2;
    for (int round=0;round<25;++round) {
        int x=42, y=43;
        #pragma omp parallel for num_threads(4) schedule(dynamic,3) lastprivate(conditional:x,y)
        for(int i=400;i>0;i-=2) {
            if(i%14==0) x=i;
            if(!i) y=i;
        }
        if(x!=14 || y!=43) return 1;
    }
    return 0;
}
EOF
cp reverse.cpp reverse.c
cat >lanes.cpp <<'EOF'
int main(void) {
    int x=42,y=43;
    #pragma omp simd lastprivate(conditional:x,y)
    for(int i=400;i>0;i-=2) {
        if(i%14==0) x=i;
        if(!i) y=i;
    }
    return x!=14 || y!=43;
}
EOF
cp lanes.cpp lanes.c
for opt in -O0 -O3; do
    "$host" -std=c++23 -fopenmp "$opt" cases.cpp -o reference
    timeout 12 ./reference
    "$cc" -std=c17 -fopenmp "$opt" cases.c -o reference
    timeout 12 ./reference
    for test in cases reverse; do
        "$c" --native-link -std=c++23 -fopenmp "$opt" "$test.cpp" -o cpp
        timeout 12 ./cpp
        "$c" -std=c17 -fopenmp "$opt" -c "$test.c" -o native.o
        "$cc" -fopenmp native.o -o ctest
        timeout 12 ./ctest
    done
    for ext in c cpp; do
        "$c" --native-object -fopenmp-simd "$opt" "lanes.$ext" -o lanes.o
        "$cc" lanes.o -o lanes
        timeout 12 ./lanes
    done
done
reject() {
    printf 'void f(void){ int x=0,a[3]={0};\n#pragma omp %s\nfor(int i=0;i<3;++i) x=i;\n}\n' "$1" > bad.cpp
    if "$host" -std=c++23 -fopenmp -c bad.cpp -o bad.o >host.log 2>&1 ||
       "$c" --native-object -std=c++23 -fopenmp bad.cpp -o bad.o >bad.log 2>&1; then
        echo "accepted invalid OpenMP $1" >&2; exit 1
    fi
    grep -q 'error:' bad.log
}
reject 'parallel for lastprivate(conditional:a)'
reject 'for lastprivate(conditional:x) lastprivate(x)'
reject 'taskloop lastprivate(conditional:x)'
reject 'teams distribute lastprivate(conditional:x)'
