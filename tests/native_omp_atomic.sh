#!/bin/sh
set -eu
ulimit -c 0
c=$(realpath "$1")
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
cd "$d"
export OMP_DYNAMIC=false OMP_WAIT_POLICY=passive OMP_NUM_THREADS=4
cat > stress.cpp <<'EOF'
#include <cstdio>
extern "C" int omp_get_thread_num() noexcept;
int main(){
 int count=0, a[8192]={}, best=-1, low=8192, chosen=-1, winners=0, mask=0;
 double total=0, f0=0.0;
 #pragma omp parallel for num_threads(4) schedule(dynamic,3)
 for (int i=0;i<8192;i++){
    int n, win;
    #pragma omp atomic capture
    n=count++;
    a[n]=i+1;
    #pragma omp atomic update
    total+=0.25;
    #pragma omp atomic compare
    if (best < i) { best=i; }
    #pragma omp atomic compare
    low=low>i?i:low;
    #pragma omp atomic compare capture
    { win = chosen==-1; if(win){chosen=i;} }
    #pragma omp atomic
    winners+=win;
    #pragma omp atomic
    mask |= 1 << omp_get_thread_num();
 }
 if(count!=8192 || total!=2048 || best!=8191 || low!=0 || winners!=1 || chosen<0) return 1;
 long sum=0; for(int i=0;i<8192;i++) sum+=a[i];
 if(sum!=8192L*8193/2) return 2;
 int x=7,v=-1,w=-1;
 #pragma omp atomic capture
 {v=x;x*=3;}
 if(v!=7||x!=21) return 3;
 #pragma omp atomic capture
 {x++;v=x;}
 if(v!=22||x!=22) return 4;
 #pragma omp atomic capture
 {v=x;x=6;}
 if(v!=22||x!=6) return 5;
 #pragma omp atomic compare capture
 if(x==4){x=12;}else{w=x;}
 if(w!=6||x!=6) return 6;
 #pragma omp atomic compare capture
 {v=x;if(x==6) { x=11; }}
 if(v!=6||x!=11) return 7;
 int *p=a;
 #pragma omp atomic
 p++;
 if(p!=a+1) return 8;
 #pragma omp atomic update
 x+=-0.5;
 if(x!=10) return 9;
 double d=-0.0;
 #pragma omp atomic compare
 if (d==f0) {d=5.0;}
 if (d!=0.0) return 10;
 int y[]={2,3,4}, i=1, j=5;
 #pragma omp atomic update
 y[i++] += j++;
 if(i!=2 || j!=6 || y[1]!=8) return 11;
 std::printf("%d %.1f %d %d %ld\n",x,total,best,low,sum);
}

EOF
cat > rw.cpp <<'EOF'
extern "C" int omp_get_thread_num();
int main(){
int n=0,a[4]={},sum=0;
#pragma omp parallel
{int k;
#pragma omp atomic capture
 k=n++;
 a[k]=1;
#pragma omp atomic update seq_cst
 sum+=k;
}
int r;
#pragma omp atomic read acquire
 r=n;
#pragma omp atomic write release
 n=8;
return n!=8||sum!=6||r!=4||a[0]+a[1]+a[2]+a[3]!=4;
}

EOF
for t in stress rw; do
    "${CXX:-g++}" -fopenmp -std=c++23 -O3 "$t.cpp" -o ref
    ./ref >expected
    for opt in -O0 -O3; do
        "$c" -fopenmp -std=c++23 "$opt" "$t.cpp" -o run
        objdump -d run | grep -q 'lock '
        for round in 1 2 3; do
            ./run >actual
            cmp expected actual
        done
    done
done
reject() {
    printf 'void f(){int i=0,x=0,y=0;\n#pragma omp atomic %s\n%s\n}\n' "$1" "$2" >bad.cpp
    if "$c" -fopenmp -c bad.cpp -o bad.o 2>err; then cat bad.cpp; exit 1; fi
    grep -q 'error: .*OpenMP atomic' err
}
reject 'read release' 'x=i;'
reject 'write acquire' 'x=i;'
reject 'read capture' 'x=i;'
reject 'compare weak' 'if(x<i){x=i;}'
reject 'update' 'x=i;'
reject 'capture' '{x=i;y++;}'
reject 'compare' 'if (x==i){y=1;}'
reject 'acquire release' 'x++;'
reject 'update' 'x=i+y;'
reject 'read' 'x++;'
echo 'OpenMP atomic operations passed'
