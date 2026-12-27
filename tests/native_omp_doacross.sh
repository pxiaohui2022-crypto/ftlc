#!/bin/sh
# Stand-alone ordered constructs use the libgomp doacross ABI.
set -eu
c=$(realpath "$1")
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
cd "$d"
export OMP_NUM_THREADS=4 OMP_THREAD_LIMIT=4 OMP_DYNAMIC=false OMP_SCHEDULE=dynamic,1 FTLC_NOCACHE=1
host=${CXX:-g++}
cc=${CC:-gcc}
cat > wave.cpp <<'EOF'
int main(){
    int a[32][32]={};
    constexpr int depth=2; int n=28,m=24;
    #pragma omp parallel for ordered(depth) schedule(dynamic,2) num_threads(4) default(none) shared(n,m,a)
    for(int i=2;i<n;i+=2) for(int j=m;j>0;j-=3) {
        #pragma omp ordered depend(sink:i-2,j) depend(sink:i,j+3)
        a[i][j] = 1 + a[i-2][j] + a[i][j+3];
        #pragma omp ordered depend(source)
    }
    for(int i=2;i<n;i+=2) for(int j=m;j>0;j-=3)
        if(a[i][j]!=1+a[i-2][j]+a[i][j+3])return 1;
}
EOF
cat > guided.cpp <<'EOF'
int main(){
 int a[18][23]={}; int last=-1, i=-1,j=-1;
 int di=2,dj=3;
 #pragma omp parallel num_threads(4) shared(a)
 {
   #pragma omp for ordered(2) lastprivate(last,i,j) schedule(guided,2)
   for(i=16; i>=2; i-=di) {
     for(j=3; j<=21; j+=dj) {
       #pragma omp ordered doacross(sink:i+2,j) doacross(sink:i,j-3)
       a[i][j]=1 + (i<16?a[i+2][j]:0) + a[i][j-3];
       last=i*100+j;
       #pragma omp ordered doacross(source:)
     }
   }
 }
 if(last!=221||i!=0||j!=24)return 1;
 for(i=16;i>=2;i-=di)for(j=3;j<=21;j+=dj)
 if(a[i][j]!=1+(i<16?a[i+2][j]:0)+a[i][j-3])return 2;
}
EOF
cat > chain.cpp <<'EOF'
#include <omp.h>
int main(){
   int a[100]={}, tid[100]={};
   #pragma omp parallel for schedule(static,1) ordered num_threads(4)
   for(int i=1;i<100;++i) {
      #pragma omp ordered depend(sink:i-1)
      tid[i]=omp_get_thread_num();
      a[i]=a[i-1]+1;
      #pragma omp ordered depend(source)
   }
   for(int i=1;i<100;++i)if(a[i]!=i||tid[i]!=(i-1)%4)return 1;
}
EOF
cat > prevm.cpp <<'EOF'
int main(){
    int a[120]={};
    #pragma omp parallel for ordered(3) collapse(2) schedule(static,1) num_threads(4)
    for(int i=0;i<4;++i) for(int j=20;j>0;j-=5) for(int k=0;k<12;k+=2) {
        #pragma omp ordered doacross(sink:omp_cur_iteration-1)
        int off=24*i+6*((20-j)/5)+k/2;
        a[off+1]=1+a[off];
        #pragma omp ordered doacross(source:omp_cur_iteration)
    }
    for(int i=0;i<=96;++i) if(a[i]!=i)return 1;
}
EOF
cat > empties.cpp <<'EOF'
int main(){
 int a=0,b=0,n=0;
 #pragma omp parallel
 {
   #pragma omp for ordered(2) reduction(+:a)
   for(int i=0;i<7;++i)for(int j=0;j<n;++j) {
     #pragma omp ordered depend(sink:i-1,j)
     ++a;
     #pragma omp ordered depend(source)
   }
   #pragma omp for ordered(2) schedule(dynamic,2) reduction(+:b)
   for(int i=n;i>0;--i)for(int j=0;j<7;++j){
     #pragma omp ordered depend(sink:i+1,j)
     ++b;
     #pragma omp ordered depend(source)
   }
   #pragma omp for reduction(+:a)
   for(int i=0;i<32;++i) ++a;
 }
 return a!=32||b!=0;
}
EOF
cat > seven.cpp <<'EOF'
int main(){
 int a[9]={};
 #pragma omp parallel for ordered(7) schedule(static,1)
 for(int i=1;i<=8;++i)
 for(int j=0;j<1;++j)
 for(int k=0;k<1;++k)
 for(int l=0;l<1;++l)
 for(int m=0;m<1;++m)
 for(int n=0;n<1;++n)
 for(int o=0;o<1;++o) {
  #pragma omp ordered depend(sink:i-1,j,k,l,m,n,o)
  a[i] = a[i-1]+1;
  #pragma omp ordered depend(source)
 }
 return a[8]!=8;
}
EOF
cat > unaligned.cpp <<'EOF'
int main(){
 int a[39]={},n=35;
 #pragma omp parallel for ordered(1) schedule(static) num_threads(4)
 for(int i=0; i<n; i+=2) {
   #pragma omp ordered doacross(sink:i-1) doacross(sink:i-2)
   a[i]=i?1+a[i-2]:1;
   #pragma omp ordered doacross(source:)
 }
 for(int i=0;i<n;i+=2) if(a[i]!=i/2+1)return 1;
}
EOF
sed 's/ordered(depth)/ordered(depth) collapse(2)/;s/depend(sink:/doacross(sink:/g;s/depend(source)/doacross(source:)/' wave.cpp >flat.cpp
sed 's/schedule(dynamic,2)/schedule(runtime)/' wave.cpp >runtime.cpp
for src in wave guided chain prevm empties seven unaligned flat runtime; do
    for opt in -O0 -O3; do
        "$host" -std=c++23 -fopenmp "$opt" "$src.cpp" -o reference
        "$c" --native-link -std=c++23 -fopenmp "$opt" "$src.cpp" -o run
        timeout 10 ./reference
        timeout 10 ./run
    done
done
# The original pointer is advanced by a number of elements. The sink
# must point to the preceding ordinal even when the address decreases.
cat > pointer.cpp <<'EOF'
int main(){
 int b[35]={};
 #pragma omp parallel for ordered(1) schedule(dynamic,1)
 for(int*p=b+32;p>=b+2;p-=2){
   #pragma omp ordered doacross(sink:p+2)
   *p=p==b+32?1:1+p[2];
   #pragma omp ordered doacross(source:)
 }
 for(int i=2;i<=32;i+=2) if(b[i]!=(34-i)/2)return 2;
}
EOF
# The previous-iteration wait must preserve earlier statements in every
# uncollapsed inner iteration. Use the same recurrence as prevm.cpp.
cat > local.cpp <<'EOF'
int main(){
    int a[120]={};
    #pragma omp parallel for ordered(3) collapse(2) schedule(static,1) num_threads(4)
    for(int i=0;i<4;++i) for(int j=20;j>0;j-=5) for(int k=0;k<12;k+=2) {
        int off=24*i+6*((20-j)/5)+k/2;
        #pragma omp ordered doacross(sink:omp_cur_iteration-1)
        a[off+1]=1+a[off];
        #pragma omp ordered doacross(source:omp_cur_iteration)
    }
    for(int i=0;i<=96;++i) if(a[i]!=i)return 1;
}
EOF
for src in pointer local; do
    for opt in -O0 -O3; do
        "$c" --native-link -std=c++23 -fopenmp "$opt" "$src.cpp" -o run
        timeout 10 ./run
    done
done
cat > wave.c <<'EOF'
int main(void){
    int a[32][32]={};
    int n=28,m=24;
    #pragma omp parallel for ordered(2) schedule(static)  num_threads(4) default(none) shared(n,m,a)
    for(int i=2;i<n;i+=2) for(int j=m;j>0;j-=3) {
        #pragma omp ordered depend(sink:i-2,j) depend(sink:i,j+3)
        a[i][j] = 1 + a[i-2][j] + a[i][j+3];
        #pragma omp ordered depend(source)
    }
    for(int i=2;i<n;i+=2) for(int j=m;j>0;j-=3)
        if(a[i][j]!=1+a[i-2][j]+a[i][j+3])return 1;
 return 0;
}
EOF
for opt in -O0 -O3; do
    "$cc" -std=c17 -fopenmp "$opt" wave.c -o reference
    "$c" -std=c17 -fopenmp "$opt" -c wave.c -o wave.o
    nm -u wave.o >symbols
    for name in GOMP_loop_ull_doacross_static_start GOMP_loop_ull_static_next GOMP_doacross_ull_post GOMP_doacross_ull_wait; do
        grep -q " U $name$" symbols
    done
    "$cc" -fopenmp wave.o -o mixed
    timeout 10 ./reference
    timeout 10 ./mixed
done
for spec in \
    'ordered(1)|depend(sink:j)' \
    'ordered(2)|depend(sink:i)' \
    'ordered(2)|depend(sink:j,i)' \
    'ordered(2)|doacross(sink:i-1,j,k)' \
    'ordered(2)|doacross(sink:i-n,j)' \
    'ordered(2)|doacross(source:other)' \
    'ordered(2)|doacross(sink:omp_cur_iteration-2)' \
    'ordered(2)|doacross(source:) depend(sink:i-1,j)' \
    'ordered(2)|depend(source) depend(source)' \
    'ordered(1) collapse(2)|depend(source)' \
    'ordered(2) schedule(nonmonotonic:dynamic)|depend(source)' \
    'ordered(2)|' \
    'ordered(3)|depend(source)' \
    'ordered(0)|depend(source)' \
    '|depend(source)'; do
    cat >bad.cpp <<EOF
extern "C" void f(int n) {
 #pragma omp parallel for ${spec%|*}
 for(int i=0;i<n;++i)for(int j=0;j<n;++j){
  #pragma omp ordered ${spec#*|}
  {}
 }
}
EOF
    if "$host" -std=c++23 -fopenmp -c bad.cpp -o bad.o 2>gcc.err; then exit 1; fi
    if "$c" --native-object -std=c++23 -fopenmp bad.cpp -o bad.o 2>err; then exit 1; fi
    grep -q 'OpenMP' err
done
echo 'native OpenMP doacross tests passed'
