#!/bin/sh
# Exercise GNU target packets and teams on the initial device. No GPU image.
set -eu
ulimit -c 0
c=$(realpath "$1")
cc=${CC:-gcc}
cxx=${CXX:-g++}
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
cd "$d"
export OMP_DYNAMIC=false OMP_NUM_THREADS=4 OMP_WAIT_POLICY=passive FTLC_NOCACHE=1
export OMP_TARGET_OFFLOAD=DISABLED

cat >teams.c <<'EOF'
#include <omp.h>
int run(int n,int m) {
    int a[96]={0}, who[3]={0}, b[n][m], sum=0;
    #pragma omp teams num_teams(3) thread_limit(2)
    {
        who[omp_get_team_num()]=omp_get_num_teams();
        #pragma omp distribute parallel for num_threads(2) dist_schedule(static,3)
        for (int i=0;i<n;++i) a[i]=omp_get_team_num()+1;
    }
    for (int i=0;i<3;++i) if (who[i]!=3) return 1;
    for (int i=0;i<n;++i) if (a[i]!=(i/3)%3+1) return 2;
    #pragma omp target data map(tofrom:a[:])
    {
        #pragma omp target update to(a[:n])
        #pragma omp target parallel for num_threads(4) map(tofrom:a[:n])
        for (int i=0;i<n;++i) a[i]+=3;
        #pragma omp target update from(a[0:n])
    }
    #pragma omp target enter data map(to:a[:n])
    #pragma omp target teams distribute parallel for num_teams(3) thread_limit(2) \
        map(from:b[:n]) map(to:a[:n]) collapse(2) reduction(+:sum) dist_schedule(static,5)
    for (int i=0;i<n;++i) for (int j=0;j<m;++j) {
        b[i][j]=i*m+j;
        sum+=b[i][j]+a[i];
    }
    #pragma omp target exit data map(from:a[:n])
    for (int i=0;i<n;++i) for (int j=0;j<m;++j) {
        if (b[i][j]!=i*m+j || a[i]!=(i/3)%3+4) return 3;
        sum-=i*m+j+a[i];
    }
    return sum!=0;
}
int main(void) {
    for (int i=1;i<=95;i+=7) if (run(i,9)) return 1;
    return 0;
}
EOF
cat >defer.c <<'EOF'
#include <omp.h>
int global=7, mapped=11;
static int captures(void) {
    int x=3, seen=0, data[8]={0};
    static int s=5;
    #pragma omp target map(tofrom:mapped)
    {
        mapped+=3;
        ++x;
        s+=2;
        data[0]=x+s;
        data[1]=omp_is_initial_device();
    }
    #pragma omp target parallel num_threads(1) map(from:seen)
    { global+=10; seen=global; }
    return x!=3 || s!=5 || data[0]!=11 || data[1]!=1 || global!=7 || mapped!=14 || seen!=17;
}
static __attribute__((noinline)) void submit(int *p,int *gate,int n,int value) {
    int first=value;
    #pragma omp target nowait depend(in:gate[0]) depend(out:p[:n]) map(from:p[:n]) firstprivate(first)
    { for (int i=0;i<n;++i) p[i]=first+value+i; }
    value=-1;
    first=-2;
    p=0;
}
static int deferred(void) {
    int data[8][19]={0}, busy=0, gate=0, ack=0;
    #pragma omp parallel num_threads(4)
    #pragma omp single
    {
        // Hold every target task until its submitting stack frame has gone.
        #pragma omp task depend(out:gate) shared(busy,ack)
        {
            double deadline=omp_get_wtime()+2;
            while (!__atomic_load_n(&busy,2) && omp_get_wtime()<deadline) {}
            if (__atomic_load_n(&busy,2)) ack=1;
            gate=1;
        }
        for (int k=0;k<8;++k) submit(data[k],&gate,19,3*k+5);
        __atomic_store_n(&busy,1,3);
        #pragma omp taskwait
    }
    if (!ack || !gate) return 1;
    for (int k=0;k<8;++k) for (int j=0;j<19;++j)
        if (data[k][j]!=2*(3*k+5)+j) return 2;
    return 0;
}
int main(void) {
    if (captures()) return 1;
    for (int i=0;i<16;++i) if (deferred()) return 2;
    return 0;
}
EOF
cp defer.c defer.cpp
for o in -O0 -O3; do
    for src in teams.c defer.c defer.cpp; do
        host=$cc
        std=-std=c17
        if [ "$src" = defer.cpp ]; then host=$cxx; std=-std=c++20; fi
        "$host" "$std" -fopenmp "$o" "$src" -o ref
        timeout 12s ./ref
        "$c" "$std" -fopenmp "$o" -c "$src" -o target.o
        nm -u target.o >symbols
        grep -q ' U GOMP_target_ext$' symbols
        if [ "$src" = teams.c ]; then
            for sym in GOMP_teams4 GOMP_teams_reg GOMP_target_data_ext GOMP_target_end_data \
                       GOMP_target_update_ext GOMP_target_enter_exit_data; do
                grep -q " U $sym$" symbols
            done
        fi
        "$host" -fopenmp target.o -o mixed
        timeout 12s ./mixed
    done
done
for ext in c cpp; do
    cat >"bad.$ext" <<'EOF'
void bad(int *p) {
    #pragma omp target map(from:p[:])
    { p[0]=42; }
}
EOF
    if "$c" -fopenmp -c "bad.$ext" -o bad.o 2>err; then exit 1; fi
    grep -q 'pointer section requires a length' err
done
echo 'native C and C++ initial-device target tests passed'
