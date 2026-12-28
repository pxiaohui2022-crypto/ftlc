#!/bin/sh
# OpenMP 6.0 directive-name modifiers, initial device only.
set -eu
ulimit -c 0
c=$(realpath "$1")
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
cd "$d"
export OMP_DYNAMIC=false OMP_NUM_THREADS=2 OMP_TARGET_OFFLOAD=DISABLED OMP_WAIT_POLICY=passive

# Older host compilers understand the equivalent nested directives.
# Each atomic counter distinguishes a per-target object from per-team
# and per-thread instances even when the teams run serially.
cat > layers.c <<'SRC'
#include <omp.h>
#include <stdio.h>
int main(void){
 int x=7, y=11, z=41, a[24]={0},b[24]={0},c[24]={0};
#ifdef NEST
 #pragma omp target map(from:a,b,c) firstprivate(x)
 {
 #pragma omp teams num_teams(3) thread_limit(2) firstprivate(y)
 {
 #pragma omp distribute parallel for num_threads(2) schedule(static) firstprivate(z)
#else
 #pragma omp target teams distribute parallel for firstprivate(target:x) firstprivate(teams:y) firstprivate(parallel:z) num_teams(3) thread_limit(2) num_threads(2) schedule(static) map(from:a,b,c)
#endif
 for(int i=0;i<24;++i) {
   int u,v;
   #pragma omp atomic capture
   u = x++;
   #pragma omp atomic capture
   v = y++;
   a[i]=u;b[i]=v;c[i]=z++;
 }
#ifdef NEST
 }
 }
#endif
 int sa=0,sb=0,sc=0;
 for(int i=0;i<24;++i){sa+=a[i];sb+=b[i];sc+=c[i];}
 printf("%d %d %d %d %d %d\n",sa,sb,sc,x,y,z);
 return sa!=444 || sb!=348 || sc!=1020 || x!=7 || y!=11 || z!=41;
}
SRC
cat > objects.cpp <<'SRC'
#include <omp.h>
#include <cstdio>
struct X {
  int n;
  static inline int constructed = 0;
  static inline int destroyed = 0;
  X(int a):n(a){}
  X(const X & x):n(x.n){
   #pragma omp atomic update
   ++constructed;
  }
  ~X(){
   #pragma omp atomic update
   ++destroyed;
  }
};
int main(){
 X x(3),y(7);int a[12]={};
 #pragma omp target teams distribute parallel for firstprivate(teams:x) firstprivate(parallel:y) num_teams(3) thread_limit(2) num_threads(2) schedule(static) map(from:a)
 for(int i=0;i<12;++i)a[i]=x.n + y.n++;
 int s=0;
 for(int i=0;i<12;++i)s+=a[i];
 std::printf("%d %d %d\n",s,X::constructed,X::destroyed);
 return s!=126 || X::constructed!=9 || X::destroyed!=9;
}
SRC
cat > scopes.c <<'SRC'
#include <omp.h>
#include <stdio.h>
static int scopes(void){
 int x=7, a[12]={0}, seed[2]={9,13}, v=17, target=3, teams=7;
 #pragma omp target teams distribute parallel for firstprivate(target:x) firstprivate(teams:x) shared(parallel:x) firstprivate(teams:seed) firstprivate(parallel:v) num_teams(3) thread_limit(2) num_threads(2) schedule(static) map(from:a)
 for(int i=0;i<12;++i){
   int u;
   #pragma omp atomic capture
   u=x++;
   a[i]=u+seed[0]+seed[1]+v++;
 }
 int sa=0;
 for(int i=0;i<12;++i) sa+=a[i];
 printf("%d %d %d %d\n",sa,x,seed[0],v);
 if(sa!=576 || x!=7 || seed[0]!=9 || v!=17) return 1;

 #pragma omp target parallel private(target:x) shared(parallel:x) map(from:a) num_threads(2)
 {
    #pragma omp single
    x=113;
    a[omp_get_thread_num()]=x;
 }
 if (x!=7 || a[0]!=113 || a[1]!=113) return 2;
 #pragma omp parallel for firstprivate(parallel for:target,teams) num_threads(3) schedule(static)
 for(int i=0;i<12;++i) a[i]=target++ + teams++;
 for(int i=0;i<12;++i) if(a[i]!=10+(i%4)*2)return 3;
 #pragma omp target teams distribute firstprivate(distribute:x) num_teams(3) map(from:a)
 for(int i=0;i<12;++i) a[i]=x++;
 for(int i=0;i<12;++i) if(a[i]!=7+i%4)return 4;
 #pragma omp parallel for firstprivate(target,teams) num_threads(3) schedule(static)
 for(int i=0;i<12;++i) a[i]=target++ + teams++;
 for(int i=0;i<12;++i) if(a[i]!=10+(i%4)*2)return 5;
 #pragma omp target teams distribute firstprivate(target:x) num_teams(3) map(from:a) nowait
 for(int i=0;i<12;++i) a[i]=x;
 x=99;
 #pragma omp taskwait
 for(int i=0;i<12;++i) if(a[i]!=7)return 6;
 return 0;
}

int main(void){
 if (scopes()) return 3;
 int x=7, y=11, z=41, a[24]={0}, b[24]={0}, c[24]={0};
 #pragma omp target teams distribute parallel for firstprivate(target:x) shared(teams:x,z,a,b,c) firstprivate(teams:y) shared(parallel:x,y,a,b,c) firstprivate(parallel:z) default(teams:none) default(parallel:none) num_teams(3) thread_limit(2) num_threads(2) schedule(static) map(from:a,b,c)
 for(int i=0;i<24;++i) {
   int u,v;
   #pragma omp atomic capture
   u=x++;
   #pragma omp atomic capture
   v=y++;
   a[i]=u;b[i]=v;c[i]=z++;
 }
 int sa=0,sb=0,sc=0;
 for(int i=0;i<24;++i){sa+=a[i];sb+=b[i];sc+=c[i];}
 printf("%d %d %d %d %d %d\n",sa,sb,sc,x,y,z);
 if(sa!=444 || sb!=348 || sc!=1020 || x!=7 || y!=11 || z!=41) return 1;
 #pragma omp target teams distribute parallel for firstprivate(target:x) firstprivate(teams:y) firstprivate(parallel:z) allocate(allocator(omp_default_mem_alloc),align(256):x,y,z) num_teams(3) thread_limit(2) num_threads(2) map(from:a)
 for(int i=0;i<24;++i)a[i]=x+y+z + (((unsigned long)&x | (unsigned long)&y | (unsigned long)&z)&255);
 for(int i=0;i<24;++i)if(a[i]!=59) {printf("%d, %d\n",i,a[i]);return 2;}
 return 0;
}
SRC

cat > parents.c <<'SRC'
#include <omp.h>
#include <stdio.h>
int main(void) {
    int x=7, a[12]={0};
#ifdef REFERENCE
    #pragma omp teams num_teams(3) default(none) shared(x,a)
    {
    #pragma omp distribute firstprivate(x) dist_schedule(static,4)
#else
    #pragma omp teams distribute num_teams(3) default(teams:none) shared(teams:x,a) firstprivate(distribute:x) dist_schedule(static,4)
#endif
    for(int i=0;i<12;i++) a[i]=x++;
#ifdef REFERENCE
    }
#endif
    for(int i=0;i<12;i++) if(a[i]!=7+i%4) return 1;
#ifdef REFERENCE
    #pragma omp parallel num_threads(3) default(none) shared(x,a)
    {
    #pragma omp for firstprivate(x) schedule(static,4)
#else
    #pragma omp parallel for num_threads(3) default(parallel:none) firstprivate(for:x) shared(parallel:x,a) schedule(static,4)
#endif
    for(int i=0;i<12;i++) a[i]+=x++;
#ifdef REFERENCE
    }
#endif
    for(int i=0;i<12;i++) if(a[i]!=14+(i%4)*2) return 2;
    return x!=7;
}
SRC
cp parents.c parents.cpp
cp layers.c layers.cpp
cp scopes.c scopes.cpp
for opt in -O0 -O3; do
    for ext in c cpp; do
        case $ext in
            c) cc="${CC:-gcc}"; std=c17 ;;
            cpp) cc="${CXX:-g++}"; std=c++20 ;;
        esac
        "$cc" -std="$std" "$opt" -fopenmp -DNEST layers."$ext" -o ref
        "$c" -std="$std" "$opt" -fopenmp layers."$ext" -o run
        for symbol in GOMP_target_ext GOMP_teams4 GOMP_parallel; do
            nm -D run | grep -q "$symbol"
        done
        ./ref >reference
        ./run >actual
        cmp actual reference
        "$cc" -std="$std" "$opt" -fopenmp -DREFERENCE parents."$ext" -o ref
        "$c" -std="$std" "$opt" -fopenmp parents."$ext" -o run
        ./ref
        ./run
        "$c" -std="$std" "$opt" -fopenmp scopes."$ext" -o run
        ./run
    done
    "$c" -std=c++20 "$opt" -fopenmp objects.cpp -o run
    ./run
done

for clause in \
  'firstprivate(simd:x)' 'firstprivate(single:x)' 'firstprivate(target parallel:x)' \
  'firstprivate(for parallel:x)' 'firstprivate(teams teams:x)' 'firstprivate(teams:x) private(teams:x)' \
  'firstprivate(target:x) map(tofrom:x)' 'shared(target:x)' 'private(parallel:x) firstprivate(for:x)' \
  'firstprivate(teams:x) firstprivate(distribute:x)' 'default(teams:none) default(teams:shared)' \
  'firstprivate(target:x) default(parallel:none)' 'default(teams:none) firstprivate(parallel:x)' \
  'firstprivate(distribute:x) default(teams:none)' 'firstprivate(for:x) default(parallel:none)' \
  'shared(parallel:x) firstprivate(for:x) shared(parallel:x)' \
  'firstprivate(distribute:x) shared(teams:x) firstprivate(distribute:x)' \
  'firstprivate(parallel:x) shared(parallel:x)' 'firstprivate(target:x,x)' 'firstprivate(teams:i)'; do
    for ext in c cpp; do
        printf 'int main(void){ int x=1,i;\n#pragma omp target teams distribute parallel for %s\nfor(i=0;i<2;++i)x++; return 0; }\n' "$clause" >bad."$ext"
        if "$c" -fopenmp -c bad."$ext" -o bad.o 2>err; then
            echo "accepted invalid $clause ($ext)" >&2
            exit 1
        fi
        case $clause in
            *:none*firstprivate*|*'default(parallel:none)'|*'default(teams:none)') grep -q "'x' is not captured" err ;;
            *) grep -q OpenMP err ;;
        esac
    done
done
