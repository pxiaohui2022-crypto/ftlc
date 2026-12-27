#!/bin/sh
# Binding determines which participants share one iteration space.
set -eu
c=$(realpath "$1")
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
cd "$d"
export OMP_NUM_THREADS=4 OMP_THREAD_LIMIT=4 OMP_DYNAMIC=false OMP_TARGET_OFFLOAD=DISABLED FTLC_NOCACHE=1
host=${CXX:-g++}
cc=${CC:-gcc}
cat > loop.cpp <<'EOF'
#include <omp.h>
int main(void){
 int a[61]={},b[61]={},c[4][10]={},n=61,sum=7, i=-2;
 #pragma omp parallel loop num_threads(4) default(none) shared(a,n) lastprivate(i) reduction(+:sum)
 for(i=0;i<n;++i){ a[i]=2*i; sum+=i; }
 if(sum!=1837||i!=61) return 1;
 #pragma omp parallel num_threads(4) default(none) shared(b,a,c,n)
 {
   int t=omp_get_thread_num();
   #pragma omp loop order(reproducible:concurrent)
   for(int j=0;j<n;++j)b[j]=a[j]+1;
   #pragma omp loop bind(parallel)
   for(int j=0;j<n;++j) a[j]=b[j]+1;
   #pragma omp loop bind(thread)
   for(int j=0;j<10;++j) c[t][j]=j+1;
 }
 for(int j=0;j<n;++j)if(a[j]!=2*j+2 || b[j]!=2*j+1)return 2;
 for(int t=0;t<4;++t)for(int j=0;j<10;++j)if(c[t][j]!=j+1)return 3;
}
EOF
cat > teams.cpp <<'EOF'
#include <omp.h>
int main(void){
 int a[61]={},b[61]={},c[61]={},n=61,initial=5,final=-1,sum=7;
 #pragma omp teams loop num_teams(3) thread_limit(2) default(none) shared(n,a) firstprivate(initial) lastprivate(final) reduction(+:sum)
 for(final=0;final<n;++final){ a[final]=final+initial; sum+=final; }
 if(sum!=1837 || final!=61 || initial!=5)return 1;
 #pragma omp teams num_teams(3) thread_limit(2) default(none) shared(b,n)
 {
    int team=omp_get_team_num();
    #pragma omp loop bind(teams)
    for(int i=0;i<n;++i) b[i]=team+1;
 }
 for(int i=0;i<n;++i) if(a[i]!=i+5||b[i]!=(i<21?1:i<41?2:3))return 2;
 #pragma omp target teams loop map(from:c) num_teams(3) thread_limit(2) default(none) shared(c,n) firstprivate(initial) reduction(+:sum)
 for(int k=0;k<n;++k) {c[k]=k+initial;sum+=k;}
 for(int k=0;k<n;++k)if(c[k]!=k+5)return 3;
 return sum!=3667;
}
EOF
cat > binds.cpp <<'EOF'
#include <omp.h>
static void apply(int n,int *v){
 #pragma omp loop bind(parallel)
 for(int i=0;i<n;++i) v[i]+=i;
}
int main(void){
 int n=12, v[12]={},t[12]={},a[12]={},b[12]={},c[12]={};
 #pragma omp parallel num_threads(4)
 {apply(n,v);}
 #pragma omp parallel loop bind(thread) num_threads(4)
 for(int i=0;i<n;++i) __atomic_fetch_add(&t[i],1,0);
 #pragma omp teams loop bind(thread) num_teams(3)
 for(int i=0;i<n;++i) __atomic_fetch_add(&a[i],1,0);
 #pragma omp teams loop bind(parallel) num_teams(3)
 for(int i=0;i<n;++i) __atomic_fetch_add(&b[i],1,0);
 #pragma omp teams loop bind(teams) num_teams(3) thread_limit(2)
 for(int i=0;i<n;++i) __atomic_fetch_add(&c[i],1,0);
 for(int i=0;i<n;++i) if(v[i]!=i||t[i]!=4||a[i]!=3||b[i]!=3||c[i]!=1)return 1;
 int total=0;
 #pragma omp target parallel loop map(tofrom:v) collapse(2) reduction(default,+:total)
 for(int i=0;i<4;++i)for(int j=0;j<3;++j){v[3*i+j]++; total+=3*i+j;}
 for(int i=0;i<12;++i)if(v[i]!=i+1)return 2;
 return total!=66;
}
EOF
cat > nesting.cpp <<'EOF'
int main(void){
 int a[24]={};
 #pragma omp parallel loop num_threads(4) shared(a)
 for(int i=0;i<6;++i){
   #pragma omp loop bind(thread)
   for(int j=0;j<4;++j)a[4*i+j]=4*i+j;
 }
 for(int i=0;i<24;++i)if(a[i]!=i)return 1;
 int v=5;
 #pragma omp teams loop num_teams(3) default(firstprivate) shared(a)
 for(int i=0;i<24;++i) a[i]+=v;
 for(int i=0;i<24;++i)if(a[i]!=i+5)return 2;
}
EOF
cat > tc.cpp <<'EOF'
int copies=0,destroyed=0;
struct X {
 int n;
 X(int n):n(n){}
 X(const X& x): n(x.n){__atomic_fetch_add(&copies,1,0);}
 ~X(){__atomic_fetch_add(&destroyed,1,0);}
};
int main(void){
 X x(17);
 int a[60]={};
 #pragma omp teams loop num_teams(3) thread_limit(2) firstprivate(x)
 for(int i=0;i<60;++i)a[i]=i+x.n;
 if(copies!=3||destroyed!=3)return 1;
 for(int i=0;i<60;++i)if(a[i]!=i+17)return 2;
}
EOF
for src in loop teams binds nesting tc; do
    for opt in -O0 -O3; do
        "$host" -std=c++23 -fopenmp "$opt" "$src.cpp" -o reference
        "$c" -std=c++23 -fopenmp "$opt" --native-link "$src.cpp" -o run
        timeout 10 ./reference
        timeout 10 ./run
        if [ "$src" != tc ]; then
            cp "$src.cpp" "$src.c"
            "$cc" -std=c17 -fopenmp "$opt" "$src.c" -o reference
            "$c" -std=c17 -fopenmp "$opt" -c "$src.c" -o kernel.o
            "$cc" -fopenmp kernel.o -o mixed
            timeout 10 ./reference
            timeout 10 ./mixed
        fi
    done
done
for code in \
    '@ loop # for(int i=0;i<n;++i) a[i]=i;' \
    '@ loop bind(other) # for(int i=0;i<n;++i) a[i]=i;' \
    '@ parallel loop schedule(static) # for(int i=0;i<n;++i) a[i]=i;' \
    '@ parallel loop bind(teams) # for(int i=0;i<n;++i) a[i]=i;' \
    '@ parallel loop lastprivate(n) # for(int i=0;i<10;++i) n=i;' \
    '@ parallel loop # for(int i=0;i<n;++i) a[i]=omp_get_thread_num();' \
    '@ parallel loop # for(int i=0;i<n;++i) { @ atomic # a[i]++; }' \
    '@ parallel loop # for(int i=0;i<n;++i) { @ task # { a[i]=i;} }' \
    '@ loop bind(thread) firstprivate(n) # for(int i=0;i<n;++i) a[i]=i;' \
    '@ teams loop default(none) shared(a) # for(int i=0;i<n;++i) a[i]=i;' \
    '@ teams loop num_threads(4) # for(int i=0;i<n;++i) a[i]=i;' \
    '@ teams loop dist_schedule(static,2) # for(int i=0;i<n;++i) a[i]=i;' \
    '@ teams loop nowait # for(int i=0;i<n;++i) a[i]=i;'; do
    {
        echo '#include <omp.h>'
        echo 'extern "C" void f(int n,int* a){'
        printf '%s\n' "$code" | sed 's/#/\n/g;s/@/\n#pragma omp/g'
        echo '}'
    } >bad.cpp
    if "$host" -std=c++23 -fopenmp -c bad.cpp -o bad.o 2>gcc.err; then exit 1; fi
    if "$c" --native-object -std=c++23 -fopenmp bad.cpp -o bad.o 2>err; then exit 1; fi
    grep -Eq 'OpenMP|not captured' err
done
echo 'native OpenMP loop and bind tests passed'
