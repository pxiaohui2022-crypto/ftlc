#!/bin/sh
# Validate exact iteration order, worksharing over floor loops, truncated
# tiles and preservation of per-iteration state across loop transforms.
set -eu
cc=$(realpath "$1")
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
cd "$d"
export OMP_DYNAMIC=false OMP_NUM_THREADS=3 OMP_WAIT_POLICY=passive FTLC_VERIFY_IR=1
cat > runtime.c <<'EOF'
#include <stdio.h>
#include <omp.h>
enum { M=19, N=31, C=3 };
static int at[M*N], tx[M*N], counts[M*N];
static void clear(void){for(int k=0;k<M*N;k++)at[k]=tx[k]=-1,counts[k]=0;}
static int tile(int n,int m){
 clear();
 int last=-4;
 long long total=0;
 int threads=1;
 #pragma omp parallel for collapse(2) schedule(static,1) reduction(+:total) lastprivate(last) num_threads(3)
 #pragma omp tile sizes(2,C+1)
 for(int i=2*n;i>=2;i-=2){
  for(int j=1;j<=m*3;j+=3){
   int k=(n-i/2)*M+(j-1)/3;
   counts[k]++;
   at[k]=i*71+j;
   tx[k]=omp_get_thread_num();
   if(k==0)threads=omp_get_num_threads();
   last=k;
   total+=at[k];
   if((k&1)==0) continue;
  }
 }
 long long sum=0;
 for(int i=0;i<N;i++)for(int j=0;j<M;j++){
   int k=i*M+j;
   int active=i<n&&j<m;
   if(counts[k]!=active)return 10;
   if(active){
    int val=(2*n-i*2)*71+1+j*3;
    if(at[k]!=val)return 11;
    if(tx[k]!=(i/2*((m+3)/4)+j/4)%threads)return 12;
    sum+=val;
   }
 }
 if(n&&m&&threads!=3)return 15;
 if(n&&m&&last!=(n-1)*M+m-1)return 13;
 if(total!=sum)return 14;
 return 0;
}
static int partial(int n){
 clear();
 int last=-4;
 long total=0;
 #pragma omp parallel for simd num_threads(3) schedule(dynamic,2) reduction(+:total) lastprivate(last)
 #pragma omp unroll partial(C+1)
 for(int i=1;i<=n;i++){
  at[i]=3*i;
  counts[i]++;
  total+=i;
  last=i;
 }
 for(int i=0;i<=N;i++){
  int active=i>0&&i<=n;
  if(counts[i]!=active)return 20;
  if(active&&at[i]!=3*i)return 21;
 }
 if(total!=n*(n+1)/2)return 22;
 if(n&&last!=n)return 23;
 return 0;
}
static int order(int n,int m){
 clear();
 int pos=0;
 #pragma omp tile sizes(2,3)
 #pragma omp tile sizes(3,2)
 for(int i=0;i<n;++i)for(int j=0;j<m;++j)at[pos++]=i*M+j;
 if(pos!=n*m)return 30;
 pos=0;
 for(int u=0;u<n;u+=6)for(int v=0;v<m;v+=6)
  for(int s=u;s<u+6&&s<n;s+=3)for(int t=v;t<v+6&&t<m;t+=2)
   for(int i=s;i<s+3&&i<n;++i)for(int j=t;j<t+2&&j<m;++j)
    if(at[pos++]!=i*M+j)return 31;
 clear();pos=0;
 #pragma omp unroll partial(3)
 #pragma omp tile sizes(3,2)
 for(int i=0;i<n;++i)for(int j=0;j<m;++j)at[pos++]=i*M+j;
 if(pos!=n*m)return 32;
 pos=0;
 for(int s=0;s<n;s+=3)for(int t=0;t<m;t+=2)
  for(int i=s;i<s+3&&i<n;++i)for(int j=t;j<t+2&&j<m;++j)
   if(at[pos++]!=i*M+j)return 33;
 return 0;
}
int main(void){
 for(int n=0;n<=N;n++){
  int r=partial(n);
  if(r){printf("partial n=%d error=%d\n",n,r);return r;}
  for(int m=0;m<=M;m++){
   r=order(n,m);
   if(!r)r=tile(n,m);
   if(r){printf("tile n=%d m=%d error=%d\n",n,m,r);return r;}
  }
 }
 puts("OK");
 return 0;
}
EOF
cat > nested.c <<'EOF'
#include <stdio.h>
#include <omp.h>
int main(void) {
 int counts[288]={0};
 #pragma omp parallel num_threads(3)
 #pragma omp single
 {
  #pragma omp taskloop collapse(2) grainsize(2) shared(counts)
  #pragma omp tile sizes(3,4)
  for (int i=0;i<17;i++) for(int j=0;j<13;j++) counts[i*13+j]++;
 }
 for(int i=0;i<221;i++)if(counts[i]!=1)return 1;
 #pragma omp parallel for collapse(2) num_threads(3) schedule(guided,1)
 for(int i=0;i<17;i++){
  #pragma omp tile sizes(3)
  for(int j=0;j<13;j++)counts[i*13+j]++;
 }
 for(int i=0;i<221;i++)if(counts[i]!=2)return 2;
 #pragma omp parallel for num_threads(3)
 for(int i=0;i<17;i++){
  #pragma omp simd
  #pragma omp unroll partial(4)
  for(int j=0;j<13;j++)counts[i*13+j]++;
 }
 for(int i=0;i<221;i++)if(counts[i]!=3)return 3;
 #pragma omp parallel for simd schedule(static,2) num_threads(3)
 #pragma omp unroll partial(2)
 #pragma omp unroll partial(3)
 for(int i=0;i<221;i++)counts[i]++;
 for(int i=0;i<221;i++)if(counts[i]!=4)return 4;
 puts("OK");
 return 0;
}
EOF
cat > edge.c <<'EOF'
#include <stdio.h>
int main(void) {
    int time[96], i=-13, j=-14, pos=0;
    #pragma omp tile sizes(4,3)
    for(i=2;i<14;i+=2)
        for(j=13;j>=2;j-=2) time[pos++]=100*i+j;
    if(i!=14 || j!=1 || pos!=36) return 1;
    pos=0;
    for(int a=2;a<14;a+=8) for(int b=13;b>=2;b-=6)
        for(int x=a;x<a+8 && x<14;x+=2) for(int y=b;y>b-6 && y>=2;y-=2)
            if(time[pos++]!=100*x+y)return 2;
    int x=100;
    #pragma omp simd linear(x:4)
    #pragma omp tile sizes(4)
    for(int k=0;k<11;k++){time[k]=x;x++;}
    for(int k=0;k<11;k++)if(time[k]!=k+100)return 3;
    if(x!=111)return 4;
    x=50;
    #pragma omp simd linear(x:3)
    #pragma omp unroll partial(3)
    for(int k=0;k<11;k++){time[k]=x;x++;}
    for(int k=0;k<11;k++)if(time[k]!=k+50)return 5;
    if(x!=61)return 6;
    #pragma omp unroll full
    for(int k=0;k<17;k+=2)time[k]=k*9;
    for(int k=0;k<17;k+=2)if(time[k]!=k*9)return 7;
    #pragma omp unroll partial(5)
    for(int k=0;k<47;k++){static int serial;time[k]=++serial;}
    for(int k=0;k<47;k++)if(time[k]!=k+1)return 8;
    #pragma omp unroll
    for(int k=0;k<39;k++){if(k%3)continue;time[k]=1;}
    for(int k=0;k<39;k++)if(time[k]!=(k%3?k+1:1))return 9;
    #pragma omp unroll partial
    for(int *p=time;p<time+43;p++)*p=7;
    for(int k=0;k<43;k++)if(time[k]!=7)return 10;
    #pragma omp tile sizes(7)
    for(int k=0;k<0;k++)time[k]=-1;
    if(time[0]!=7)return 11;
    puts("OK");
    return 0;
}
EOF
cat > coalesce.c <<'EOF'
#include <stdio.h>
#include <omp.h>
int main(void){
 int owner[260], hits[260];
 double a[260],b[260];
 for(int n=0;n<=257;n++){
  for(int i=0;i<260;i++)owner[i]=-1,hits[i]=0,a[i]=i*0.25,b[i]=4*i;
  #pragma omp parallel num_threads(3)
  {
   int tid=omp_get_thread_num();
   #pragma omp for simd schedule(static,2)
   #pragma omp unroll partial(4)
   for(int i=0;i<n;i++){owner[i]=tid;hits[i]++;}
  }
  for(int i=0;i<260;i++){
    if(hits[i]!=(i<n))return 1;
    if(owner[i]!=(i<n?(i/8)%3:-1))return 2;
  }
  double sum=0;
  #pragma omp parallel for simd schedule(dynamic,1) num_threads(3) reduction(+:sum)
  #pragma omp unroll partial(4)
  for(int i=n;i>0;--i)sum+=a[i-1]*b[i-1];
  if(sum!=n*(n-1)*(2*n-1)/6)return 3;
  #pragma omp parallel for simd schedule(static) num_threads(3)
  #pragma omp unroll partial(4)
  for(int i=2*n; i>=2; i-=2)hits[i/2-1]++;
  for(int i=0;i<260;i++)if(hits[i]!=2*(i<n))return 4;
  #pragma omp simd
  #pragma omp unroll partial(4)
  for(int i=0;i<n;i++)a[i]+=1.25*b[i];
  for(int i=0;i<260;i++)if(a[i]!=i*(i<n?5.25:0.25))return 5;
 }
 puts("OK");
 return 0;
}
EOF
cat > asm.c <<'EOF'
void partial(volatile int *p,int n){
#pragma omp unroll partial(4)
 for(int i=0;i<n;i++)p[i]=3*i;
}
void full(volatile int *p){
#pragma omp unroll full
 for(int i=0;i<7;i++)p[i]=3*i;
}
void fill(volatile int *p,int n){
#pragma omp tile sizes(4)
 for(int i=0;i<n;i++)p[i]=3*i;
}
double sum(const double*p,int n){
 double s=0;
#pragma omp simd reduction(+:s)
#pragma omp unroll partial(4)
 for(int i=0;i<n;i++)s+=p[i];
 return s;
}
double tsum(const double*p,int n){
 double s=0;
#pragma omp simd reduction(+:s)
#pragma omp tile sizes(128)
 for(int i=0;i<n;i++)s+=p[i];
 return s;
}
EOF
for lang in c cpp; do
    flags="-std=c17"
    if [ "$lang" = cpp ]; then
        flags="-std=c++23"
        for f in runtime nested edge coalesce; do cp "$f.c" "$f.cpp"; done
    fi
    for opt in -O0 -O3; do
        for f in runtime nested edge coalesce; do
            mode=-fopenmp
            if [ "$f" = edge ]; then mode=-fopenmp-simd; fi
            "$cc" --native-link "$flags" "$mode" "$opt" "$f.$lang" -o run
            ./run
        done
    done
done
"$cc" --native-link -fopenmp -O3 -std=c17 -march=x86-64-v3 -c asm.c -o code.o
objdump -d -M intel --disassemble=full code.o >full.asm
objdump -d -M intel --disassemble=partial code.o >partial.asm
test "$(grep -c 'mov .*DWORD PTR \[' full.asm)" -eq 7
if grep -Eq '[[:space:]]j[a-z]+[[:space:]]' full.asm; then exit 1; fi
test "$(grep -c 'mov .*DWORD PTR \[' partial.asm)" -ge 4
objdump -d --disassemble=sum code.o | grep -Eq 'vaddpd.*%ymm'
objdump -d --disassemble=tsum code.o | grep -Eq 'vaddpd.*%ymm'
bad() {
    printf 'void f(int n,int *p){\n%b\n%s\n}\n' "$1" "$2" >bad.c
    if "$cc" --native-link -fopenmp -std=c17 -O2 -c bad.c -o bad.o 2>err; then
        cat bad.c >&2
        exit 1
    fi
    grep -q 'error:' err || { cat err >&2; exit 1; }
}
one='for(int i=0;i<n;i++)p[i]++;'
two='for(int i=0;i<n;i++)for(int j=0;j<n;j++)p[i*n+j]++;'
for directive in 'tile' 'tile sizes()' 'tile sizes(2,)' 'tile sizes(0)' 'tile sizes(-1)' 'tile sizes(n)' \
    'tile sizes(1.5)' 'tile sizes(1,2,3)' 'unroll partial(0)' 'unroll partial(n)' 'unroll partial()' \
    'unroll partial(1.5)' 'unroll full' 'unroll full partial(4)' 'unroll full(3)'; do
    bad "#pragma omp $directive" "$two"
done
bad '#pragma omp tile sizes(2,3)' 'for(int i=0;i<n;i++)for(int j=i;j<n;j++)p[j]++;'
bad '#pragma omp unroll partial(3)' 'for(int i=0;i<n;i++)if(i>2)break;'
bad '#pragma omp parallel for\n#pragma omp unroll full' 'for(int i=0;i<8;i++)p[i]++;'
bad '#pragma omp simd\n#pragma omp unroll' "$one"
bad '#pragma omp parallel for collapse(2)\n#pragma omp tile sizes(3)' "$two"
bad '#pragma omp tile sizes(2,3)\n#pragma omp unroll partial(2)' "$two"
echo 'OpenMP tile and unroll checks passed'
