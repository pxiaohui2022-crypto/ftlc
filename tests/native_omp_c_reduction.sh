#!/bin/sh
set -eu
ulimit -c 0
c=$(realpath "$1")
host=${CC:-gcc}
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
cd "$d"
export OMP_DYNAMIC=false OMP_WAIT_POLICY=passive
cat >kernel.c <<'EOF'
#ifdef __cplusplus
#error C reductions require the C front end
#endif
extern int omp_get_thread_num(void);
extern int omp_get_max_threads(void);
typedef struct { double sum; int n; } Stats;
typedef struct { int sum,tag; } Tagged;
static void merge(Tagged* a,const Tagged* b) { a->sum+=b->sum; }
static void start(Tagged* a,const Tagged* orig) { a->sum=0; a->tag=orig->tag; }
#pragma omp declare reduction(add:Stats:omp_out.sum+=omp_in.sum,omp_out.n+=omp_in.n) initializer(omp_priv=(Stats){0,0})
#pragma omp declare reduction(add:Tagged:merge(&omp_out,&omp_in)) initializer(start(&omp_priv,&omp_orig))
#pragma omp declare reduction(add:int,double:omp_out+=omp_in) initializer(omp_priv=0)
static int users(void) {
    Stats s={0.5,3},a[4]={0},b[6]={0};
    Tagged tag={4,3};
    int n=1;
    unsigned mask=0;
    double sum=0.25;
    #pragma omp parallel for default(none) reduction(add:s,a,b[1:4],tag,n,sum) reduction(|:mask)
    for(int i=0;i<64;++i) {
        mask|=1u<<omp_get_thread_num();
        s.n++; s.sum+=0.5*i;
        a[i%4].n++; a[i%4].sum+=0.5;
        b[1+i%4].n++; b[1+i%4].sum+=0.25;
        tag.sum+=tag.tag; n++; sum+=0.5;
    }
    if(mask!=(1u<<omp_get_max_threads())-1 || s.n!=67 || s.sum!=1008.5) return 1;
    if(tag.sum!=196 || tag.tag!=3 || n!=65 || sum!=32.25) return 2;
    if(b[0].n || b[5].n) return 3;
    for(int i=0;i<4;++i)
        if(a[i].n!=16 || a[i].sum!=8 || b[i+1].n!=16 || b[i+1].sum!=4) return 4;
    #pragma omp declare reduction(+:Stats:omp_out.n+=omp_in.n) initializer(omp_priv=(Stats){0,0})
    #pragma omp parallel for reduction(+:s,n)
    for(int i=0;i<64;++i) { s.n++; n++; }
    return s.n!=131 || n!=129 ? 5 : 0;
}
static void slice(int* p,int lo,int len) {
    #pragma omp parallel for schedule(dynamic,3) reduction(+:p[lo:len])
    for(int i=0;i<160;++i) p[lo+i%len]++;
}
static int rows(int n,int m) {
    int a[n][m];
    ++m;
    for(int i=0;i<n;++i) for(int j=0;j<m-1;++j) a[i][j]=0;
    #pragma omp parallel for default(none) shared(n,m) collapse(2) reduction(+:a)
    for(int i=0;i<n;++i) for(int j=0;j<m-1;++j) a[i][j]+=i+j;
    #pragma omp parallel for default(none) shared(n,m) collapse(2) reduction(+:a[1:n-2][:])
    for(int i=1;i<n-1;++i) for(int j=0;j<m-1;++j) a[i][j]+=10;
    for(int i=0;i<n;++i) for(int j=0;j<m-1;++j)
        if(a[i][j]!=i+j+(i>0 && i<n-1?10:0)) return 15;
    return 0;
}
static int sections(void) {
    int a[12]={1,2,3,4,5,6,7,8,9,10,11,12};
    int x[3][5][4]={0},z[3]={0};
    int prod[3]={2,2,2},hi[2]={-100,-100};
    double v[7]={1,2,3,4,5,6,7};
    slice(a,3,5);
    for(int i=0;i<12;++i) if(a[i]!=i+1+(i>=3&&i<8?32:0)) return 6;
    #pragma omp parallel for reduction(+:x[1][2:3][0:4],z[1])
    for(int i=0;i<36;++i) { x[1][2+i/4%3][i%4]++; z[1]++; }
    if(z[0] || z[1]!=36 || z[2]) return 7;
    for(int i=0;i<3;++i) for(int j=0;j<5;++j) for(int k=0;k<4;++k)
        if(x[i][j][k]!=(i==1 && j>=2?3:0)) return 8;
    #pragma omp parallel for reduction(*:prod) reduction(max:hi)
    for(int i=0;i<12;++i) { prod[i%3]*=2; if(hi[i%2]<i-20) hi[i%2]=i-20; }
    if(prod[0]!=32 || prod[1]!=32 || prod[2]!=32 || hi[0]!=-10 || hi[1]!=-9) return 9;
    #pragma omp parallel for reduction(+:v[2:])
    for(int i=0;i<50;++i) v[2+i%5]+=0.5;
    for(int i=0;i<7;++i) if(v[i]!=i+1+(i>=2?5:0)) return 10;
    return 0;
}
typedef struct { unsigned a,b; } Affine;
static void compose(Affine* x,const Affine* y) { x->b=x->b*y->a+y->b; x->a*=y->a; }
#pragma omp declare reduction(comp:Affine:compose(&omp_out,&omp_in)) initializer(omp_priv=(Affine){1,0})
static int scans(void) {
    Affine x={1,5};
    unsigned b[40]={0},val=5;
    #pragma omp parallel for reduction(inscan,comp:x)
    for(int i=0;i<40;++i) {
        x.a=3; x.b=i+1;
        #pragma omp scan inclusive(x)
        b[i]=x.b;
    }
    for(unsigned i=0;i<40;++i) { val=val*3+i+1; if(val!=b[i]) return 11; }
    if(x.b!=val) return 12;
    for(int n=0;n<32;++n) {
        double sum=1.5,out[32]={0};
        int best=10,bins[32]={0};
        #pragma omp parallel for reduction(inscan,+:sum) reduction(inscan,max:best)
        for(int i=0;i<n;++i) {
            out[i]=sum; bins[i]=best;
            #pragma omp scan exclusive(sum,best)
            sum+=i*0.25; if(i>best) best=i;
        }
        if(sum!=1.5+n*(n-1)*0.125 || best!=(n<=11?10:n-1)) return 13;
        for(int i=0;i<n;++i)
            if(out[i]!=1.5+i*(i-1)*0.125 || bins[i]!=(i<=11?10:i-1)) return 14;
    }
    return 0;
}
int run_reductions(void) {
    int e=users();
    if(e) return e;
    e=sections();
    if(e) return e;
    e=rows(8,13);
    if(e) return e;
    return scans();
}
EOF
cat >main.c <<'EOF'
int run_reductions(void);
int main(void) { return run_reductions(); }
EOF
cat >serial.c <<'EOF'
#ifndef OFFSET
#define OFFSET 0
#endif
typedef struct { int n; } Count;
#pragma omp declare reduction(add:Count:omp_out.n+=omp_in.n) initializer(omp_priv=(Count){0})
int main(void) {
    Count total={4};
    int a[6]={0},sum=3,prefix[20]={0};
    #pragma omp simd reduction(add:total) reduction(+:a[OFFSET:4])
    for(int i=0;i<64;++i) { total.n+=i; a[OFFSET+i%4]++; }
    if(total.n!=2020) return 1;
    for(int i=0;i<6;++i) if(a[i]!=(i>=OFFSET && i<OFFSET+4?16:0)) return 1;
    #pragma omp simd reduction(inscan,+:sum)
    for(int i=0;i<20;++i) {
        sum+=i;
        #pragma omp scan inclusive(sum)
        prefix[i]=sum;
    }
    for(int i=0;i<20;++i) if(prefix[i]!=3+i*(i+1)/2) return 2;
    return sum!=193;
}
EOF
for opt in -O0 -O3; do
    for compiler in "$host" "$c"; do
        "$compiler" -std=c17 -Werror -fopenmp "$opt" -c kernel.c -o kernel.o
        "$host" -std=c17 -fopenmp "$opt" main.c kernel.o -o run
        for t in 1 2 4; do OMP_NUM_THREADS=$t timeout 15s ./run; done
        "$compiler" -std=c17 -Werror -fopenmp-simd "$opt" serial.c -o run
        ./run
        if readelf -d run | grep -q libgomp; then exit 1; fi
    done
    # GCC 16's C SIMD-only codegen misplaces the nonzero-offset section.
    # Check every entry against the closed form above, including both guards.
    "$c" -std=c17 -Werror -fopenmp-simd -DOFFSET=1 "$opt" serial.c -o run
    ./run
done
reject() {
    cat >bad.c
    for compiler in "$host" "$c"; do
        if "$compiler" -std=c17 -fopenmp -c bad.c -o bad.o >bad.log 2>&1; then
            echo "$compiler accepted $1" >&2
            exit 1
        fi
        grep -q 'error:' bad.log || { cat bad.log; exit 1; }
    done
}
reject external <<'EOF'
int k=1;
#pragma omp declare reduction(u:int:omp_out+=omp_in+k)
int main(void){int n=0;
#pragma omp parallel for reduction(u:n)
for(int i=0;i<10;++i)n++;
}
EOF
reject duplicate <<'EOF'
#pragma omp declare reduction(u:int:omp_out+=omp_in)
#pragma omp declare reduction(u:int:omp_out+=omp_in)
EOF
reject noncontiguous <<'EOF'
int main(void){int x[5][3]={0};
#pragma omp parallel for reduction(+:x[1:3][0:2])
for(int i=0;i<18;++i)x[1+i/2%3][i%2]++;
}
EOF
reject bounds <<'EOF'
int main(void){int x[5]={0};
#pragma omp parallel for reduction(+:x[1:5])
for(int i=0;i<10;++i)x[1]++;
}
EOF
reject missing_scan <<'EOF'
int main(void){int n=0;
#pragma omp parallel for reduction(inscan,+:n)
for(int i=0;i<10;++i){n++;}
}
EOF
echo 'native C declared reductions, array sections and scan passed'
