#!/bin/sh
set -eu
c=$(realpath "$1")
host=${CXX:-g++}
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
cd "$d"
export OMP_DYNAMIC=false OMP_WAIT_POLICY=passive
cat > sums.cpp <<'EOF'
extern "C" double sumd(const double* a, int n) {
    double s = 1.25;
    #pragma omp simd reduction(+:s)
    for (int i=0; i<n; ++i) s+=a[i];
    return s;
}
extern "C" float sumf(const float* a, int n) {
    float s = 2.5f;
    #pragma omp simd reduction(+:s)
    for (int i=0; i<n; ++i) s+=a[i];
    return s;
}
extern "C" double dot(const double* a, const double* b, int n) {
    double s = 0;
    #pragma omp simd simdlen(4) reduction(+:s)
    for (int i=0; i<n; ++i) s+=a[i]*b[i];
    return s;
}
extern "C" float dotf(const float* a, const float* b, int n) {
    float s = 0;
    #pragma omp simd reduction(+:s)
    for (int i=0; i<n; ++i) s+=a[i]*b[i];
    return s;
}
extern "C" double multi(const double* a, const double* b, int n) {
    double s=1, t=-2;
    #pragma omp simd reduction(+:s,t)
    for (int i=0; i<n; ++i) {
        s+=a[i];
        t+=a[i]*b[i];
    }
    return s-2*t;
}
extern "C" double team(const double* a, int n) {
    double s = 3;
    #pragma omp parallel for simd schedule(static) reduction(+:s)
    for (int i=0; i<n; ++i) s+=a[i];
    return s;
}
extern "C" double strict(const double* a, int n) {
    double s=0;
    for (int i=0; i<n; ++i) s+=a[i];
    return s;
}
extern "C" float short_f(const float* a, int n) {
    float s=0;
    #pragma omp simd simdlen(4) reduction(+:s)
    for (int i=0; i<n; ++i) s+=a[i];
    return s;
}
extern "C" double short_d(const double* a, int n) {
    double s=0;
    #pragma omp simd simdlen(2) reduction(+:s)
    for (int i=0; i<n; ++i) s+=a[i];
    return s;
}
extern "C" double subtract(const double* a, int n) {
    double s=0;
    #pragma omp simd reduction(+:s)
    for (int i=0; i<n; ++i) s-=a[i];
    return s;
}
extern "C" double fused(const double* a, const double* b, int n) {
    double s=0;
    #pragma omp simd reduction(+:s)
    for (int i=0; i<n; ++i) s=__builtin_fma(a[i],b[i],s);
    return s;
}
extern "C" double adjacent(const double* a, const double* b, int n) {
    double s=0;
    #pragma omp simd reduction(+:s)
    for (int i=0; i<n; ++i) s+=a[i];
    double t=0;
    for (int i=0; i<n; ++i) t+=b[i];
    return s+t;
}
extern "C" double limited(const double* a, int n) {
    double s=0;
    #pragma omp simd safelen(1) reduction(+:s)
    for (int i=0; i<n; ++i) s+=a[i];
    return s;
}
extern "C" double overlap(const double* a, double* b, int n) {
    double s=0;
    #pragma omp simd safelen(1) reduction(+:s)
    for (int i=0; i<n; ++i) {
        b[i]=a[i]+1;
        s+=b[i];
    }
    return s;
}
EOF
cat > check.cpp <<'EOF'
extern "C" double sumd(const double*, int);
extern "C" float sumf(const float*, int);
extern "C" double dot(const double*, const double*, int);
extern "C" float dotf(const float*, const float*, int);
extern "C" double multi(const double*, const double*, int);
extern "C" double team(const double*, int);
extern "C" double strict(const double*, int);
extern "C" float short_f(const float*, int);
extern "C" double short_d(const double*, int);
extern "C" double subtract(const double*, int);
extern "C" double fused(const double*, const double*, int);
extern "C" double adjacent(const double*, const double*, int);
extern "C" double limited(const double*, int);
extern "C" double overlap(const double*, double*, int);
int main() {
    double a[260], b[260];
    float x[260], y[260];
    // Bounded dyadic inputs are exact in every reduction order.
    long sum=0, product=0;
    for (int n=0; n<=257; ++n) {
        if (sumd(a+1,n)!=1.25+sum/16. || sumf(x+1,n)!=2.5+sum/16.) return 1;
        if (dot(a+1,b+2,n)!=product/128. || dotf(x+1,y+2,n)!=product/128.) return 2;
        if (multi(a+1,b+2,n)!=5+sum/16.-product/64.) return 3;
        if (team(a+1,n)!=3+sum/16.) return 4;
        if (short_f(x+1,n)!=sum/16. || short_d(a+1,n)!=sum/16.) return 8;
        if (subtract(a+1,n)!=-sum/16. || fused(a+1,b+2,n)!=product/128.) return 9;
        int u=n*17%31-15, v=n*19%23-11;
        sum+=u;
        product+=u*v;
        a[n+1]=x[n+1]=u/16.;
        b[n+2]=y[n+2]=v/8.;
    }
    // Neither an ordinary sum nor a one-lane loop may change order.
    double values[4]={0x1p60,1.,-0x1p60,1.};
    for (int i=0; i<256; ++i) a[i]=values[i%4];
    if (strict(a,256)!=1. || limited(a,256)!=1.) return 5;
    for (int i=0; i<256; ++i) b[i]=1;
    if (adjacent(b,a,256)!=257.) return 10;
    a[0]=0;
    if (overlap(a,a+1,256)!=256*257/2) return 6;
    for (int j=0; j<=256; ++j) if (a[j]!=j) return 7;
    return 0;
}
EOF
for mode in -fopenmp -fopenmp-simd; do
    "$c" --native-link "$mode" -std=c++23 -march=x86-64-v3 -ffp-contract=off -O3 -c sums.cpp -o sums.o
    for name in sumd sumf dot dotf multi strict limited short_f short_d subtract fused; do
        objdump -d --disassemble="$name" sums.o >asm
        grep -q "<$name>:" asm
        case "$name" in
            strict|limited) if grep -Eq 'vaddp[sd]' asm; then exit 1; fi ;;
            short_f|short_d) grep -Eq 'vaddp[sd].*%xmm' asm; if grep -q '%ymm' asm; then exit 1; fi ;;
            subtract) grep -Eq 'vsubpd.*%ymm' asm ;;
            fused) grep -Eq 'vfmadd[0-9]+pd.*%ymm' asm ;;
            *) grep -Eq 'vaddp[sd].*%ymm' asm || { echo "scalar reduction in $name"; exit 1; } ;;
        esac
    done
    if [ "$mode" = -fopenmp-simd ] && nm -u sums.o | grep -Eq 'GOMP_|omp_'; then exit 1; fi
    if grep -qw avx2 /proc/cpuinfo; then
        "$host" -O0 "$mode" check.cpp sums.o -o check
        for threads in 1 2 4; do OMP_NUM_THREADS=$threads ./check; done
    fi
done
echo 'native OpenMP SIMD reduction checks passed'
