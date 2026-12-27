#!/bin/sh
# Verify logical order explicitly. A compiler that ignores the directive
# would produce the same final array in a pointwise numerical kernel.
set -eu
c=$(realpath "$1")
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
cd "$d"
export FTLC_VERIFY_IR=1 OMP_NUM_THREADS=3 OMP_DYNAMIC=false OMP_WAIT_POLICY=passive
cat >order.c <<'EOF'
static int reversed(int n){
    int a[64],count=0;
    int i=89;
    #pragma omp reverse apply(reversed: unroll partial(3))
    for(i=2*n;i>0;i-=2) {
        if(i==6)continue;
        a[count++]=i;
    }
    if(i!=0 || count!=n-(n>=3))return 1;
    int k=0;
    for(int j=0;j<n;++j)if(j!=2 && a[k++]!=2*(j+1))return 2;
    return 0;
}
static int swapped(int n,int m,int p){
    int a[6][5][4]={0},count=0,i=-1,j=-1,k=-1;
    #pragma omp interchange permutation(1+2,1,2)
    for(i=0;i<n;++i){
        for(j=m-1;j>=0;--j) {
            for(k=0;k<p;++k)a[i][j][k]=++count;
        }
    }
    if(count!=n*m*p || i!=n || j!=-1 || k!=(n&&m?p:-1))return 3;
    for(int x=0;x<n;x++)for(int y=0;y<m;y++)for(int z=0;z<p;z++)
        if(a[x][y][z]!=(z*n+x+1)*m-y)return 4;
    return 0;
}
int main(void){
    for(int n=0;n<63;++n)if(reversed(n))return 1;
    for(int n=0;n<7;n++)for(int m=0;m<6;m++)for(int p=0;p<5;p++)
        if(swapped(n,m,p))return 2;
    int pos=0;
    #pragma omp interchange
    for(int i=0;i<5;i++)
       for(int j=0;j<4;j++)if(pos++!=5*j+i)__builtin_trap();
    return pos!=20;
}
EOF
cat >work.c <<'EOF'
#include <omp.h>
int main(void){
    int a[13][9]={0},last=-1,t=0;
    #pragma omp parallel for collapse(2) schedule(static,1) lastprivate(last) reduction(+:t)
    #pragma omp interchange
    for(int i=0;i<13;i++)for(int j=0;j<9;j++){
        int pos=j*13+i;
        a[i][j]=omp_get_thread_num()+1;
        ++t;
        last=pos;
        if(pos==116)continue;
    }
    if(t!=117||last!=116)return 1;
    for(int i=0;i<13;i++)for(int j=0;j<9;j++)
        if(a[i][j]!=(j*13+i)%3+1)return 2;
    int b[113]={0};
    #pragma omp parallel for schedule(static,1) lastprivate(last)
    #pragma omp reverse
    for(int i=0;i<113;i++){
        b[i]=omp_get_thread_num()+1;
        last=i;
    }
    if(last!=0)return 3;
    for(int i=0;i<113;i++)if(b[i]!=(112-i)%3+1)return 4;
    return 0;
}
EOF
cp order.c order.cpp
for opt in -O0 -O3; do
    "$c" -std=c17 -fopenmp "$opt" order.c -o run
    ./run
    "$c" -std=c++23 -fopenmp-simd "$opt" order.cpp -o run
    ./run
    "$c" -std=c17 -fopenmp "$opt" work.c -o run
    ./run
done
fail(){
    printf 'void f(void){\n#pragma omp %s\n%s\n}\n' "$1" "$2" >err.c
    if "$c" -std=c17 -fopenmp -fsyntax-only err.c >err 2>&1; then exit 1; fi
    grep -q 'error:' err
}
nest='for(int i=0;i<3;++i)for(int j=0;j<5;++j);'
for perm in '1' '1,1' '2,3' '0,1' '1,2,3';do
    fail "interchange permutation($perm)" "$nest"
done
fail 'reverse permutation(1,2)' "$nest"
fail 'interchange' 'for(int i=0;i<3;++i)for(int j=0;j<i;++j);'
fail 'interchange' 'for(int i=0;i<3;++i){int x=3;for(int j=0;j<5;++j);}'
