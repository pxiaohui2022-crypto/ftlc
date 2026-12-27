#!/bin/sh
# Cross the GNU vector function ABI in both directions, without LTO.
set -eu
cc=$(realpath "$1")
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
cd "$d"
export FTLC_NOCACHE=1 FTLC_VERIFY_IR=1
cat > abi.c <<'EOF'
#pragma omp declare simd
double square(double x){return x*x;}
#pragma omp declare simd
float plus(float x,float y){return x+y;}
#pragma omp declare simd simdlen(4) uniform(c) notinbranch
double scale(double x, double c){return c*x;}
#pragma omp declare simd simdlen(4) linear(p:2) uniform(c) inbranch
double stepper(double *p, int c){return p[c];}
#pragma omp declare simd simdlen(4) linear(p:stride) uniform(c,stride)
double variable(double *p, double x, int stride, int c){return p[c]+x;}
#pragma omp declare simd simdlen(8) linear(i:-2) uniform(a)
int subi(int *a, int i, int x){return a[i]-x;}
#pragma omp declare simd simdlen(4) uniform(c) aligned(c:64) notinbranch
void output(double *c, int i, double v) { c[i]=v; }
#pragma omp declare simd
int cvt(double x){return x;}
#pragma omp declare simd
double cvt2(int x){return x;}
#pragma omp declare simd simdlen(32) inbranch linear(p:1) uniform(k)
void mark(int *p,int k){*p=k;}
#pragma omp declare simd simdlen(4) linear(i:2) notinbranch
#pragma omp declare simd simdlen(4) linear(i:2) inbranch
int rename_par(int i);
int rename_par(int j){return j+2;}
#pragma omp declare simd inbranch uniform(table)
double choose(double x,const double *table){return table[(int)x];}
#pragma omp declare simd notinbranch uniform(a) linear(i:1)
double at(const double *a,int i){return a[i];}
#pragma omp declare simd notinbranch uniform(k) linear(p:1)
double offset(const double *p,int k){return p[k];}
#pragma omp declare simd inbranch
float inv(float x){return 1.f/x;}
enum { stride_name=2, constant_stride=3 };
#pragma omp declare simd uniform(stride_name) linear(p:val,step(stride_name))
double shadow(double *p,int stride_name){return p[0];}
#pragma omp declare simd linear(i:step(constant_stride),val)
int named_step(int i){return 5*i;}
EOF
cat > caller.c <<'EOF'
#pragma omp declare simd
extern double square(double x);
#pragma omp declare simd notinbranch uniform(c) simdlen(4)
extern double scale(double x,double c);
#pragma omp declare simd
extern float plus(float a,float b);
void sq(double* y,const double* x,int n){
#pragma omp simd
 for(int i=0;i<n;++i)y[i]=square(x[i]);
}
void sc(double* y,const double* x,double c,int n){
#pragma omp simd
 for(int i=0;i<n;++i)y[i]=scale(x[i],c);
}
void ad(float* y,const float* x,int n){
#pragma omp simd
 for(int i=0;i<n;++i)y[i]=plus(x[i],x[i]);
}
EOF
cat > main.c <<'EOF'
#include <stdio.h>
extern void sq(double*,const double*,int);
extern void sc(double*,const double*,double,int);
extern void ad(float*,const float*,int);
int main(void) {
    double a[129], b[129], c[129]; float x[129], y[129];
    for (int i=0; i<129; ++i) x[i]=a[i]=i*0.125 - 10;
    for (int n=0; n<129; ++n) {
        y[n]=b[n]=c[n]=-99;
        sq(b,a,n); sc(c,a,1.25,n); ad(y,x,n);
        for (int j=0; j<n; ++j)
            if (b[j]!=a[j]*a[j] || c[j]!=a[j]*1.25 || y[j]!=x[j]+x[j]) {
                printf("wrong %d[%d] input %g, results %g %g %g\n",n,j,a[j],b[j],c[j],(double)y[j]); return 1;
            }
        if (y[n]!=-99 || c[n]!=-99 || b[n]!=-99) return 2;
    }
    puts("OK");
}
EOF
# Direct ABI calls exercise forms that a loop vectorizer might decline,
# including split arguments, hidden aggregate returns and all 16 masks.
cat > check.c <<'EOF'
#include <stdio.h>
#include <stdint.h>
typedef double D2 __attribute__((vector_size(16)));
typedef double D4 __attribute__((vector_size(32)));
typedef int I4 __attribute__((vector_size(16)));
typedef int I8 __attribute__((vector_size(32)));
typedef long L2 __attribute__((vector_size(16)));
typedef long L4 __attribute__((vector_size(32)));
typedef float F4 __attribute__((vector_size(16)));
typedef float F8 __attribute__((vector_size(32)));
typedef struct { D2 lo,hi; } D2x2;
typedef struct { I4 lo,hi; } I4x2;
extern I4x2 _ZGVcM8uln2v_subi(int*,int,I4,I4,I4,I4);
extern I4 _ZGVdN4l2_rename_par(int);
extern D2 _ZGVbN2v_square(D2);
extern D4 _ZGVcN4v_square(D4);
extern D4 _ZGVdN4v_square(D4);
extern D4 _ZGVdM4v_square(D4,L4);
extern D2x2 _ZGVbN4vu_scale(D2,D2,double);
extern D4 _ZGVdN4vu_scale(D4,double);
extern F8 _ZGVdN8vv_plus(F8,F8);
extern D4 _ZGVcM4l16u_stepper(double*,int,L4);
extern D4 _ZGVdM4l16u_stepper(double*,int,L4);
extern D4 _ZGVdN4ls2vuu_variable(double*,D4,int,int);
extern I8 _ZGVdN8uln2v_subi(int*,int,I8);
extern I8 _ZGVdN8v_cvt(D4,D4);
extern D4 _ZGVdN4v_cvt2(I4);
extern void _ZGVdN4ua64vv_output(double*,I4,D4);
#define ASSERT(x) do{if(!(x)){printf("failed %d %s\n",__LINE__,#x);return 1;}}while(0)
int main(void) {
 D2 x={1,2},y={3,4};
 D4 a={1,2,3,4},b={5,6,7,8};
 F8 f={1,2,3,4,5,6,7,8};
 I8 i={0,1,2,3,4,5,6,7};
 I4 q={0,1,2,3};
 int ints[24]; for(int j=0;j<24;j++)ints[j]=j*3;
 _Alignas(64) double t[32]; for(int j=0;j<32;j++)t[j]=j+5;
 D2 u=_ZGVbN2v_square(x);
 D4 v=_ZGVcN4v_square(a),w=_ZGVdN4v_square(a);
 D2x2 s=_ZGVbN4vu_scale(x,y,5.);
 D4 d=_ZGVdN4vu_scale(a,5.);
 F8 r=_ZGVdN8vv_plus(f,f);
 D4 p=_ZGVdN4ls2vuu_variable(t+12,a,-3,1);
 I8 z=_ZGVdN8uln2v_subi(ints,17,i);
 I8 cv=_ZGVdN8v_cvt(a,b);
 D4 cu=_ZGVdN4v_cvt2(q);
 for (int j=0;j<2;j++){ASSERT(u[j]==x[j]*x[j]);ASSERT(s.lo[j]==x[j]*5.);ASSERT(s.hi[j]==y[j]*5.);}
 for (int j=0;j<4;j++){ASSERT(v[j]==a[j]*a[j]);ASSERT(w[j]==v[j]);ASSERT(d[j]==a[j]*5.);ASSERT(p[j]==t[13-3*j]+a[j]);ASSERT(cu[j]==j);}
 for (int j=0;j<8;j++){ASSERT(r[j]==2*f[j]);ASSERT(z[j]==ints[17-2*j]-j);ASSERT(cv[j]==j+1);}
 for(int m=0;m<16;m++){
   L4 mask;for(int j=0;j<4;j++)mask[j]=-(long)((m>>j)&1);
   D4 g=_ZGVdM4v_square(a,mask);
   D4 h=_ZGVcM4l16u_stepper(m?t:0,2,mask), k=_ZGVdM4l16u_stepper(m?t:0,2,mask);
   for(int j=0;j<4;j++)if(mask[j]){ASSERT(g[j]==a[j]*a[j]);ASSERT(h[j]==t[2+2*j]);ASSERT(k[j]==h[j]);}
 }
 _ZGVdN4ua64vv_output(t,q,a);
 for(int j=0;j<4;j++)ASSERT(t[j]==a[j]);
 I4 renamed=_ZGVdN4l2_rename_par(7);
 for(int j=0;j<4;j++)ASSERT(renamed[j]==9+2*j);
 for(int m=0;m<256;m++){
   I4 lo,hi,other={4,5,6,7};
   for(int j=0;j<4;j++){lo[j]=-((m>>j)&1);hi[j]=-((m>>(j+4))&1);}
   I4x2 s=_ZGVcM8uln2v_subi(m?ints:0,17,q,other,lo,hi);
   for(int j=0;j<4;j++){
      if(lo[j])ASSERT(s.lo[j]==ints[17-2*j]-j);
      if(hi[j])ASSERT(s.hi[j]==ints[9-2*j]-4-j);
   }
 }
 printf("OK\n");
}
EOF
cat > conditional.c <<'EOF'
#pragma omp declare simd inbranch uniform(table)
extern double choose(double x,const double *table);
#pragma omp declare simd notinbranch uniform(a) linear(i:1)
extern double at(const double *a,int i);
#pragma omp declare simd notinbranch uniform(k) linear(p:1)
extern double offset(const double *p,int k);
#pragma omp declare simd inbranch
extern float inv(float x);
void masked(double *dst,const double *src,int n,const double *table){
    #pragma omp simd
    for(int i=0;i<n;i++) if(src[i]>=0.) dst[i]=choose(src[i],table);
}
void otherwise(double *dst,const double *src,int n,const double *table){
    #pragma omp simd
    for(int i=0;i<n;i++) dst[i]=src[i]<0. ? -3. : choose(src[i],table);
}
void reciprocals(float *dst,const float *src,int n){
    #pragma omp simd
    for(int i=0;i<n;i++) if(src[i]>0.) dst[i]=inv(src[i]);
}
void indices(double *dst,const double *src,int n){
    #pragma omp simd
    for(int i=0;i<n;i++) dst[i]=at(src,i);
}
void pointers(double *dst,const double *src,int n){
    #pragma omp simd
    for(int i=0;i<n;i++) dst[i]=offset(src+i,1);
}
EOF
cat > verify.c <<'EOF'
extern void masked(double*,const double*,int,const double*);
extern void otherwise(double*,const double*,int,const double*);
extern void reciprocals(float*,const float*,int);
extern void indices(double*,const double*,int);
extern void pointers(double*,const double*,int);
int main(void){
    double a[144],b[144],t[144];
    float c[144],d[144];
    for(int i=0;i<144;i++){ a[i]=-1.0e9; t[i]=i+3.25; }
    masked(b,a,144,0);
    for(int m=0;m<16;m++) for(int n=0;n<132;n++){
        for(int i=0;i<144;i++){
            int on=m&(1<<(i%4));
            a[i]=on?i:-1.0e9; c[i]=on?i+1:0; b[i]=d[i]=-50;
        }
        masked(b,a,n,t);
        reciprocals(d,c,n);
        for(int i=0;i<144;i++){
            if(b[i]!=(i<n && a[i]>=0?t[i]:-50)) return 1;
            if(d[i]!=(i<n && c[i]>0?1.f/c[i]:-50)) return 2;
        }
        otherwise(b,a,n,t);
        for(int i=0;i<n;i++) if(b[i]!=(a[i]<0?-3:t[i])) return 3;
        indices(b,a,n);
        for(int i=0;i<n;i++) if(b[i]!=a[i]) return 4;
        pointers(b,a,n);
        for(int i=0;i<n;i++) if(b[i]!=a[i+1]) return 5;
    }
    return 0;
}
EOF
run=0
if grep -qw avx2 /proc/cpuinfo; then run=1; fi
for lang in c cpp; do
    if [ "$lang" = c ]; then
        flags="-std=c17"
        host=${GCC:-gcc}
    else
        flags="-std=c++23 -fnative-cxx"
        host=${GXX:-g++}
        for name in abi caller main conditional verify; do cp "$name.c" "$name.cpp"; done
    fi
    for arch in x86-64 x86-64-v3; do
        opts="-O3 -march=$arch -fopenmp-simd"
        for name in abi caller; do
            "$host" $opts -c "$name.$lang" -o "host-$name.o"
            "$cc" --native-link $flags $opts -c "$name.$lang" -o "ft-$name.o"
        done
        for side in host ft; do
            nm -g --defined-only "$side-abi.o" | awk '$3 ~ /^_ZGV/ {print $3}' | sort > "$side.names"
        done
        test -s ft.names
        diff -u host.names ft.names
        nm -u ft-caller.o >calls
        if [ "$arch" = x86-64 ]; then
            grep -q '_ZGVbN2v_.*square' calls
        else
            grep -q '_ZGVdN4v_.*square' calls
            grep -q '_ZGVdN4vu_.*scale' calls
            grep -q '_ZGVdN8vv_.*plus' calls
            "$cc" --native-link $flags $opts -c "conditional.$lang" -o conditional.o
            nm -u conditional.o >calls
            grep -q '_ZGVdM4vu_.*choose' calls
            grep -q '_ZGVdM8v_.*inv' calls
            grep -q '_ZGVdN4ul_.*at' calls
            grep -q '_ZGVdN4l8u_.*offset' calls
            for provider in ft host; do
                "$host" -O2 "verify.$lang" conditional.o "$provider-abi.o" -o conditional
                if [ "$run" = 1 ]; then ./conditional; fi
            done
        fi
        "$host" -O2 "main.$lang" ft-abi.o host-caller.o -o host-to-ft
        "$host" -O2 "main.$lang" host-abi.o ft-caller.o -o ft-to-host
        if [ "$arch" = x86-64 ] || [ "$run" = 1 ]; then
            ./host-to-ft
            ./ft-to-host
        fi
    done
done
cat > scalar.c <<'EOF'
#pragma omp declare simd notinbranch
extern double only(double x);
#pragma omp declare simd inbranch
extern double masked_only(double x);
#pragma omp declare simd notinbranch uniform(c)
extern double un(double x,double c);
#pragma omp declare simd notinbranch linear(i:2)
extern double twice(double x,int i);
void fallback(double* y,const double* x,int n){
    for(int i=0;i<n;i++) y[i]=only(x[i]);
    #pragma omp simd
    for(int i=0;i<n;i++) if(x[i]>0) y[i]=only(x[i]);
    #pragma omp simd
    for(int i=0;i<n;i++) y[i]=masked_only(x[i]);
    #pragma omp simd safelen(1)
    for(int i=0;i<n;i++) y[i]=only(x[i]);
    #pragma omp simd if(0)
    for(int i=0;i<n;i++) y[i]=only(x[i]);
    #pragma omp simd
    for(int i=0;i<n;i++) y[i]=un(x[i],x[i]);
    #pragma omp simd
    for(int i=0;i<n;i++) y[i]=twice(x[i],i);
}
EOF
"$cc" --native-link -std=c17 -march=x86-64-v3 -O3 -fopenmp-simd -c scalar.c -o scalar.o
if nm -u scalar.o | grep -q _ZGV; then exit 1; fi
for opt in -O0 -O3; do
    "$cc" --native-link -std=c17 -fopenmp "$opt" -c abi.c -o ft.o
    "${GCC:-gcc}" -march=x86-64-v3 -O2 check.c ft.o -o check
    if [ "$run" = 1 ]; then ./check; fi
done
objdump -d --disassemble=_ZGVdN4v_square ft.o | grep -Eq 'vmulpd.*%ymm'
objdump -d --disassemble=_ZGVeN16vv_plus ft.o | grep -Eq 'vaddps.*%zmm'
# A pure GP-register clone lets us test split AVX-512 mask arguments on
# earlier CPUs too, provided that no EVEX instruction has been emitted.
cat > masks.c <<'EOF'
extern void _ZGVeM32l4u_mark(int*,int,unsigned,unsigned);
int main(void) {
    int t[32]={0};
    _ZGVeM32l4u_mark(0,77,0,0);
    _ZGVeM32l4u_mark(t,77,0x55aa,0xaabb);
    for(int i=0;i<32;i++) if(t[i]!=((0xaabb55aau>>i)&1)*77) return 1;
    return 0;
}
EOF
objdump -d --disassemble=_ZGVeM32l4u_mark ft.o > mark.asm
"${GCC:-gcc}" masks.c ft.o -o masks
if [ "$run" = 1 ] && ! grep -Eq ':[[:space:]]+62 |%zmm|%k[0-7]' mark.asm; then ./masks; fi
for clause in 'uniform(z)' 'linear(x)' 'linear(i:s)' 'linear(i:0)' 'aligned(i:16)' 'linear(i:step(2),step(3))' \
              'linear(i) uniform(i)' 'notinbranch inbranch' 'simdlen(0)' 'simdlen(4) simdlen(8)'; do
    printf '#pragma omp declare simd %s\ndouble f(double x,int i,int s){ return x; }\n' "$clause" >bad.c
    if "$cc" --native-link -fopenmp-simd -std=c17 -c bad.c -o bad.o 2>err; then
        cat bad.c >&2
        exit 1
    fi
    grep -q 'error:' err || { cat err >&2; exit 1; }
done
echo 'native OpenMP declare simd ABI checks passed'
