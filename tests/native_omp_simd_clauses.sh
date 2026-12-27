#!/bin/sh
set -eu
c=$(realpath "$1")
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
cd "$d"
export OMP_DYNAMIC=false OMP_WAIT_POLICY=passive OMP_NUM_THREADS=3
cat > clauses.cpp <<'EOF'
#ifdef _OPENMP
extern "C" int omp_get_num_threads();
extern "C" int omp_get_thread_num();
static int seen[3];
bool enable_worker() {
    seen[omp_get_thread_num()]=omp_get_num_threads();
    return true;
}
#endif
extern "C" double conditional(const double* a, int n, bool ok) {
    double s=0;
    #pragma omp simd if(simd:ok) reduction(+:s)
    for (int i=0;i<n;++i) s+=a[i];
    return s;
}
extern "C" double restricted(const double* a, int n) {
    constexpr int limit=4;
    double s=0;
    #pragma omp simd safelen(limit/2) reduction(+:s)
    for (int i=0;i<n;++i) s+=a[i];
    return s;
}
int main(int argc, char**) {
    constexpr int alignment=16;
    alignas(64) int a[514]={}, b[514]={};
    int *base=b+511, d=-2, checks=0;
    for (int n=0;n<128;++n) {
        int x=111, y=17, *p=base, idx=-9;
        #pragma omp simd linear(x,y:d) linear(p:step(-2)) aligned(a,b:alignment*4) nontemporal(a,b) if(simd:++checks) safelen(8) simdlen(4)
        for (idx=3;idx<n*2+3;idx+=2) {
            a[idx]=x+y;
            *p=idx;
            p-=2;
            x+=d;
            y+=d;
            if (idx==n*2+1) continue;
        }
        if (checks!=n+1 || x!=111-2*n || y!=17-2*n || p!=base-2*n || idx!=3+n*2) return 1;
        for (int t=0;t<n;++t)
            if (a[t*2+3]!=128-4*t || base[-2*t]!=t*2+3) return 2;
        x=7;
        #pragma omp parallel for simd linear(x:3) default(none) shared(a,n) if(parallel:argc) if(simd:0) schedule(dynamic,2)
        for (int i=3*n-1;i>=0;i-=3) { a[i]=x; x+=3; }
        if (x!=7+n*3) return 3;
        for (int t=0;t<n;++t) if (a[3*(n-t)-1]!=7+3*t) return 4;
        x=1;
        #pragma omp parallel for simd linear(x) collapse(2) schedule(static,1) order(concurrent)
        for (int i=0;i<n;++i) for (int j=0;j<2;++j) b[i*2+j]=x++;
        if (x!=1+n*2) return 5;
        for (int t=0;t<n*2;++t) if (b[t]!=1+t) return 6;
    }
    double v[256]={};
    for (int i=0;i<256;++i) v[i]=i;
    if (conditional(v,256,true)!=32640 || restricted(v,256)!=32640) return 7;
    double values[4]={0x1p60,1.,-0x1p60,1.};
    for (int i=0;i<256;++i) v[i]=values[i%4];
    if (conditional(v,256,false)!=1.) return 8;
    double s=0;
    #pragma omp parallel for simd if(argc==0) default(none) shared(v,argc) reduction(+:s)
    for (int i=0;i<256;++i) s+=v[i];
    if (s!=1.) return 9;
#ifdef _OPENMP
    int total=0;
    #pragma omp parallel for simd num_threads(3) if(simd:enable_worker()) reduction(+:total)
    for (int i=0;i<400;++i) total+=i;
    if (total!=79800 || seen[0]!=3 || seen[1]!=3 || seen[2]!=3) return 10;
#endif
    return 0;
}
EOF
# Inspect just the two functions. Local, unnamed worker symbols can otherwise
# appear in the disassembly of the last exported function in an object.
sed '/^int main/,$d' clauses.cpp >kernels.cpp
for mode in -fopenmp -fopenmp-simd; do
    for level in -O0 -O3; do
        "$c" --native-link "$mode" -std=c++23 "$level" clauses.cpp -o clauses
        ./clauses
    done
    "$c" --native-link "$mode" -std=c++23 -O3 -march=x86-64-v3 -c kernels.cpp -o clauses.o
    objdump -d --disassemble=conditional clauses.o >asm
    grep -Eq 'vaddpd.*%ymm' asm
    objdump -d --disassemble=restricted clauses.o >asm
    grep -Eq 'vaddpd.*%xmm' asm
    if grep -q '%ymm' asm; then exit 1; fi
done
reject() {
    printf 'void f(int n){ int a[16], x=0;\n#pragma omp %s\nfor(int i=0;i<n;++i) a[i]=i;\n}\n' "$1" >bad.cpp
    if "$c" --native-link -fopenmp -std=c++23 -c bad.cpp -o bad.o 2>err; then
        cat bad.cpp >&2
        exit 1
    fi
    grep -q 'error:' err || { cat err >&2; exit 1; }
}
reject 'simd aligned(x:64)'
reject 'simd aligned(a) aligned(a)'
reject 'simd aligned(a:0)'
reject 'simd aligned(a:n)'
reject 'simd nontemporal(a,a)'
reject 'simd nontemporal(missing)'
reject 'simd linear(x:1.5)'
reject 'simd linear(a:1)'
reject 'simd linear(x) private(x)'
reject 'simd linear(x:step(2),step(3))'
reject 'simd if(parallel:n)'
reject 'parallel for simd if(n) if(simd:n)'
reject 'simd if(simd:n) if(simd:0)'
reject 'simd simdlen(2.5)'
reject 'simd safelen(n)'
reject 'simd safelen(3) simdlen(4)'
reject 'simd order(concurrent) order(concurrent)'
reject 'parallel for simd ordered order(concurrent)'
echo 'native OpenMP SIMD clause checks passed'
