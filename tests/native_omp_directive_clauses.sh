#!/bin/sh
set -eu
ulimit -c 0
c=$(realpath "$1")
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
cd "$d"
export OMP_DYNAMIC=false OMP_TARGET_OFFLOAD=DISABLED OMP_WAIT_POLICY=passive
cat > clauses.c <<'SRC'
#include <omp.h>
#include <stdio.h>
int main(void){
    int a[48]={0}, sum=0;
#ifdef REFERENCE
    #pragma omp target teams distribute parallel for map(from:a) if(target:1) if(parallel:1) \
        num_teams(3) thread_limit(2) num_threads(2) dist_schedule(static,16) \
        schedule(static,4) proc_bind(close)
#else
    #pragma omp target teams distribute parallel for map(target,from:a) if(target:1) if(parallel for:1) \
        num_teams(teams:3) thread_limit(teams:2) num_threads(parallel:2) dist_schedule(distribute:static,16) \
        schedule(for:static,4) proc_bind(parallel:close)
#endif
    for(int i=0;i<48;++i) a[i]=10*omp_get_team_num()+omp_get_thread_num();
    for(int i=0;i<48;++i){
        if(a[i]!=10*(i/16)+(i/4)%2) return 1;
        printf("%d ",a[i]);
    }
    // Ordinary expressions with directive names must not consume a label.
    int target=0, parallel=0;
    #pragma omp target parallel if(target) num_threads(3) map(tofrom:sum)
    {
        #pragma omp atomic update
        ++sum;
    }
    #pragma omp target parallel if(parallel) num_threads(3) map(tofrom:sum)
    {
        #pragma omp atomic update
        ++sum;
    }
    if(sum!=2) return 2;
#ifdef REFERENCE
    #pragma omp parallel for simd num_threads(2) if(parallel:0) if(simd:0) \
        simdlen(4) safelen(8) schedule(static) collapse(2)
#else
    #pragma omp parallel for simd num_threads(2) if(parallel for simd:0) \
        simdlen(simd:4) safelen(simd:8) schedule(for:static) collapse(for simd:2)
#endif
    for(int i=0;i<6;++i) for(int j=0;j<8;++j) a[8*i+j]=8*i+j;
    for(int i=0;i<48;++i) if(a[i]!=i) return 3;
    #pragma omp parallel num_threads(3) shared(sum)
    {
#ifdef REFERENCE
        #pragma omp masked filter(2)
#else
        #pragma omp masked filter(masked:2)
#endif
        sum+=omp_get_thread_num();
    }
    printf("%d\n",sum);
    return sum!=4;
}
SRC
cp clauses.c clauses.cpp
for ext in c cpp; do
    case $ext in
        c) cc="${CC:-gcc}"; std=c17 ;;
        cpp) cc="${CXX:-g++}"; std=c++20 ;;
    esac
    for opt in -O0 -O3; do
        "$cc" -std="$std" "$opt" -fopenmp -DREFERENCE clauses."$ext" -o host
        "$c" -std="$std" "$opt" -fopenmp clauses."$ext" -o run
        ./host >reference
        ./run >actual
        cmp reference actual
    done
    for clause in 'if(teams:1)' 'if(target:0) if(target parallel:0)' \
        'if(parallel for:1) if(parallel:0)' 'if(simd:1) if(1)' \
        'schedule(parallel:static)' 'proc_bind(teams:close)' 'safelen(teams:4)' \
        'dist_schedule(for:static)' 'num_teams(target:4)' 'collapse(parallel:1)' \
        'map(target,target,from:a)' 'if(target:)'; do
        printf 'int main(void){int a[2];\n#pragma omp target teams distribute parallel for simd %s\nfor(int i=0;i<2;i++) a[i]=0;}\n' "$clause" >bad."$ext"
        if "$c" -fopenmp -c bad."$ext" -o bad.o 2>err; then
            echo "accepted $clause ($ext)" >&2
            exit 1
        fi
        grep -q OpenMP err || { cat err; exit 1; }
    done
done
