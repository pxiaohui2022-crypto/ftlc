#!/bin/sh
set -eu
ulimit -c 0
c=$(realpath "$1")
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
cd "$d"
export OMP_DYNAMIC=false OMP_WAIT_POLICY=passive OMP_NUM_THREADS=4
# Compare libgomp's initial-device path. A device image is not required.
export OMP_TARGET_OFFLOAD=DISABLED
cat > teams.cpp <<'SRC'
#include <omp.h>
#include <cstdio>
int run(int n){
 int a[128]={}, b[128]={}, mask=0,t=9,sum=1, initial=-1, after=0;
 int who[8]={};
 #pragma omp teams num_teams(3) thread_limit(2)
 {
     int z=omp_get_team_num();
     who[z]=omp_get_num_teams();
     #pragma omp distribute parallel for num_threads(2) dist_schedule(static,3)
     for(int k=0;k<n;k++) {a[k]=10*omp_get_team_num()+omp_get_thread_num()+1;}
 }
 for(int k=0;k<3;k++) if(who[k]!=3) return 1;
 #pragma omp target map(from:initial,after) firstprivate(t)
 {initial=omp_is_initial_device(); t=7; after=omp_get_level();}
 if(initial!=1 || after!=0 || t!=9) return 2;
 #pragma omp target teams distribute parallel for map(tofrom:b[0:n]) num_teams(3) thread_limit(2) num_threads(2) dist_schedule(static,3) if(target: n>2) if(parallel: n>0) reduction(+:sum) reduction(|:mask) lastprivate(t)
 for(int k=0;k<n;k++){
    int rank=omp_get_team_num();
    int worker=omp_get_thread_num();
    b[k]=rank*10+worker+1;
    sum+=k;
    mask|=1<<rank;
    t=k;
 }
 if(t!=(n ? n-1:9) || sum!=1+n*(n-1)/2) return 3;
 if(mask!=((1<<((n+2)/3>3 ? 3 : (n+2)/3))-1)) return 4;
 for(int k=0;k<n;k++){
    if (a[k]!=b[k] || (b[k]-1)/10!=k/3%3) return 5;
 }
 int tally=0;
 #pragma omp target data map(tofrom:b[:n])
 {
   #pragma omp target update to(b[0:n])
   #pragma omp target parallel for num_threads(4) map(tofrom:b[0:n])
   for(int k=0;k<n;k++) b[k]+=3;
   #pragma omp target update from(b[0:n])
 }
 #pragma omp target enter data map(to:a[0:n])
 #pragma omp target teams distribute parallel for num_teams(4) collapse(2) map(tofrom:a[0:n]) thread_limit(2) reduction(+:tally)
 for (int i=0;i<3;i++) for(int j=0;j<n;j++) tally+=i+a[j];
 #pragma omp target exit data map(from:a[0:n])
 for(int k=0;k<n;k++) { if(b[k]!=a[k]+3) return 6; tally-=3*(a[k]+1);}
 if(tally) return 7;
 if(omp_get_num_teams()!=1 || omp_get_team_num()!=0) return 8;
 std::printf("%d %d %d %d\n",n,t,mask,sum);
 return 0;
}
int main(){for(int j=1;j<=103;j+=3) if(int r=run(j)) return r;return 0;}
SRC
cat > dependency.cpp <<'SRC'
#include <omp.h>
int test(int n){
 int a[32]={}, first=3;
 #pragma omp parallel num_threads(3)
 {
    #pragma omp single
    {
       #pragma omp target nowait depend(out:a[0:n]) map(from:a[0:n])
       { for(int k=0;k<n;k++) a[k]=k+first; }
       #pragma omp target nowait depend(inout:a[:n]) map(tofrom:a[:n])
       { for(int k=0;k<n;k++) a[k]*=3; }
       #pragma omp taskwait
    }
 }
 for(int k=0;k<n;++k) if(a[k]!=3*(k+3))return 1;
 return 0;
}
int main(){ for(int j=0;j<30;j++) if(test(29)) return 1; }
SRC
for file in teams dependency; do
    for opt in -O0 -O3; do
        "${CXX:-g++}" -std=c++20 -fopenmp "$opt" "$file.cpp" -o reference
        "$c" -std=c++20 -fopenmp "$opt" "$file.cpp" -o native
        nm -D native | grep -q GOMP_target_ext
        if [ "$file" = teams ]; then
            for call in GOMP_teams4 GOMP_teams_reg GOMP_target_data_ext GOMP_target_update_ext GOMP_target_enter_exit_data; do
                nm -D native | grep -q "$call"
            done
        fi
        ./reference >ref
        ./native >out
        cmp ref out
    done
done
for op in 'target data' 'target update' 'target enter data map(from:x)' 'target exit data map(to:x)' 'target map(delete:x)' 'target teams distribute dist_schedule(dynamic)'; do
    printf 'int main() { int x=0;\n#pragma omp %s\n{}\n}\n' "$op" > bad.cpp
    if "$c" -std=c++20 -fopenmp bad.cpp -o bad 2>err; then echo "accepted $op"; exit 1; fi
    grep -q OpenMP err
done
