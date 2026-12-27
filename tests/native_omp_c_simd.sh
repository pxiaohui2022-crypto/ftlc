#!/bin/sh
set -eu
c=$(realpath "$1")
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
cd "$d"
export OMP_DYNAMIC=false OMP_WAIT_POLICY=passive OMP_NUM_THREADS=3
cat > simd.c <<'EOF'
#ifdef __cplusplus
#error OpenMP C directives must remain in C mode
#endif
enum { alignment=32, width=4 };
double limited(const double *restrict data, int n, int enabled) {
    double s=0;
    #pragma omp simd simdlen(width/2) safelen(width) if(simd:enabled) reduction(+:s)
    for (int i=0;i<n;++i) s+=data[i];
    return s;
}
EOF
cat > check.c <<'EOF'
double limited(const double *,int,int);
int main(void) {
    _Alignas(64) int a[260]={0}, b[260]={0};
    enum { A=32 };
    int step=-2;
    for (int n=0;n<=128;++n) {
        int x=20, *p=b+258;
        #pragma omp simd aligned(a,b:A*2) nontemporal(a,b) linear(x,p:step) if(simd:n>3)
        for (int i=1;i<2*n;i+=2) {
            a[i]=x;
            *p=i;
            p+=step;
            x+=step;
        }
        if (x!=20-2*n || p!=b+258-2*n) return 1;
        for (int k=0;k<n;++k)
            if (a[k*2+1]!=20-2*k || b[258-2*k]!=2*k+1) return 2;
        x=1;
        #pragma omp parallel for simd schedule(dynamic,2) default(none) shared(a,n) linear(x:3) if(parallel:n>2) if(simd:n>7)
        for (int i=n-1;i>=0;--i) { a[i]=x; x+=3; }
        if (x!=1+3*n) return 3;
        for (int k=0;k<n;++k) if (a[n-1-k]!=1+3*k) return 4;
    }
    double data[256], seq[]={0x1p60,1.,-0x1p60,1.};
    for (int i=0;i<256;++i) data[i]=i;
    if (limited(data,256,1)!=32640.) return 5;
    for (int i=0;i<256;++i) data[i]=seq[i%4];
    return limited(data,256,0)!=1.;
}
EOF
for mode in -fopenmp -fopenmp-simd; do
    for opt in -O0 -O3; do
        "$c" --native-link "$mode" -std=c17 "$opt" simd.c check.c -o check
        ./check
    done
    "$c" --native-link "$mode" -std=c17 -O3 -march=x86-64-v3 -c simd.c -o simd.o
    objdump -d --disassemble=limited simd.o >asm
    grep -Eq 'vaddpd.*%xmm' asm
    if grep -q '%ymm' asm; then exit 1; fi
done
for clause in 'aligned(a:n)' 'aligned(x:16)' 'nontemporal(undeclared)' 'linear(x:1.5)' \
              'linear(z)' 'simdlen(2.5)' 'safelen(n)' 'simdlen(4) safelen(3)'; do
    printf 'void f(int n){ int a[16], x=0; double z=0;\n#pragma omp simd %s\nfor(int i=0;i<n;++i) a[i]=i;\n}\n' "$clause" >bad.c
    if "$c" --native-link -fopenmp -std=c17 -c bad.c -o bad.o 2>err; then
        cat bad.c >&2
        exit 1
    fi
    grep -q 'error:' err || { cat err >&2; exit 1; }
done
echo 'native C OpenMP SIMD clause checks passed'
