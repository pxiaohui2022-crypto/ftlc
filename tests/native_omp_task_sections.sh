#!/bin/sh
# Verify the remap key, initialization flag and placement for a whole
# array or contiguous section across independently compiled tasks.
set -eu
ulimit -c 0
c=$(realpath "$1")
host=${CXX:-g++}
cc=${CC:-gcc}
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
cd "$d"
export OMP_NUM_THREADS=4 OMP_THREAD_LIMIT=8 OMP_DYNAMIC=false OMP_TARGET_OFFLOAD=DISABLED FTLC_NOCACHE=1
cat >submit.c <<'C'
#ifdef __cplusplus
void submit(int *p,int n,int *q) noexcept {
#else
__attribute__((nothrow)) void submit(int *p,int n,int *q) {
#endif
    #pragma omp task firstprivate(n) in_reduction(+:p[1:n],q[0])
    {
        for(int i=1;i<=n;++i) p[i]+=3*i;
        #pragma omp task in_reduction(+:q[0])
        { *q+=4; }
    }
}
C
cat >test.c <<'C'
#ifdef __cplusplus
void submit(int*,int,int*) noexcept;
#else
__attribute__((nothrow)) void submit(int*,int,int*);
#endif
struct Pair { int sum, tag; };
#pragma omp declare reduction(merge: struct Pair: omp_out.sum+=omp_in.sum) initializer(omp_priv={0,omp_orig.tag})
static int run(int n){
    int a[5]={7,0,0,0,11}, b=2, k=n;
    struct Pair v[2]={{1,9},{2,11}};
    #pragma omp parallel
    #pragma omp single
    #pragma omp taskgroup task_reduction(+:a[1:k],b) task_reduction(merge:v)
    {
        for(int i=0;i<5;i++) submit(a,k,&b);
        #pragma omp taskloop in_reduction(merge:v[:2]) nogroup grainsize(2)
        for(int i=0;i<20;i++) v[i%2].sum+=v[i%2].tag;
        #pragma omp target nowait in_reduction(+:a[1:k])
        { a[2]+=7; }
        k=0;
    }
    return a[0]!=7 || a[1]!=15 || a[2]!=37 || a[3]!=45 || a[4]!=11 || b!=22
        || v[0].sum!=91 || v[1].sum!=112;
}
static int rows(void){
    int a[4][2]={{7,0},{1,2},{3,4},{5,6}};
    #pragma omp parallel default(none) reduction(task,+:a[1:2][:]) num_threads(3)
    {
        a[1][0]++;
        #pragma omp task in_reduction(+:a[1:2][0:2])
        { a[2][1]+=2; }
    }
    return a[0][0]!=7 || a[1][0]!=4 || a[1][1]!=2 || a[2][0]!=3 || a[2][1]!=10 || a[3][0]!=5;
}
static int ordered_work(int n){
    int a[2]={1,2}, seen=0;
    #pragma omp parallel
    {
        #pragma omp for schedule(guided,2) ordered(1) reduction(task,+:a)
        for(int i=0;i<n;++i) {
            #pragma omp task in_reduction(+:a)
            { a[1]+=3; }
            #pragma omp ordered depend(sink:i-1)
            if(seen!=i) __builtin_abort();
            seen++;
            #pragma omp ordered depend(source)
            a[0]+=i;
        }
    }
    return seen!=n || a[1]!=2+3*n || a[0]!=1+n*(n-1)/2;
}
static int variable(int n) {
    int a[n];
    for(int i=0;i<n;i++) a[i]=i;
    #pragma omp parallel
    #pragma omp single
    #pragma omp taskgroup task_reduction(+:a)
    {
        #pragma omp task in_reduction(+:a)
        { a[1]+=sizeof(a)/sizeof(int); }
        #pragma omp target in_reduction(+:a)
        { a[2]+=6; }
    }
    return a[0]!=0 || a[1]!=n+1 || a[2]!=8 || a[n-1]!=n-1;
}
static int inputs(int ix) {
    int a[3]={0,0,0}, gate=0, n=2;
    #pragma omp parallel num_threads(3)
    #pragma omp single
    #pragma omp taskgroup task_reduction(+:a)
    {
        #pragma omp task in_reduction(+:a)
        { a[ix]+=5; a[ix+1]+=4; }
        #pragma omp task depend(out:gate) shared(n)
        { n=0; }
        // A dependent task sees updates made by its predecessor even
        // when the input looks like a read-only arithmetic index.
        #pragma omp task depend(in:gate) in_reduction(+:a)
        { a[n]+=8; }
    }
    return a[0]!=8 || a[1]!=5 || a[2]!=4;
}
static int shifted(int low) {
    int a[5]={1,2,3,4,5}, matrix[3][2]={{1,2},{3,4},{5,6}};
    int *p=a+3, (*q)[2]=matrix+1;
    #pragma omp parallel num_threads(3)
    #pragma omp single
    #pragma omp taskgroup task_reduction(+:p[-2:3],q[-1:2][:])
    {
        #pragma omp task in_reduction(+:p[low:3],q[-1:2][:])
        { p[-2]+=7; p[-1]+=9; p[0]+=11; q[-1][0]+=12; q[0][1]+=14; }
    }
    return a[0]!=1 || a[1]!=9 || a[2]!=12 || a[3]!=15 || a[4]!=5
        || matrix[0][0]!=13 || matrix[1][1]!=18 || matrix[2][0]!=5;
}
static int remainder(int n, int low) {
    int a[n];
    for (int i=0; i<n; ++i) a[i]=i;
    #pragma omp parallel num_threads(3)
    #pragma omp single
    #pragma omp taskgroup task_reduction(+:a[low:])
    {
        #pragma omp task in_reduction(+:a[1:])
        { a[1]+=2; a[4]+=5; }
    }
    return a[0]!=0 || a[1]!=3 || a[4]!=9;
}
int main(void){
    return run(3) || rows() || ordered_work(0) || ordered_work(31) || variable(11) || inputs(1)
        || shifted(-2) || remainder(5,1);
}
C
cat >classes.cpp <<'CPP'
struct Count {
    int value, tag;
    static int live;
    Count(int v, int t):value(v),tag(t) {
        #pragma omp atomic
        ++live;
    }
    ~Count() {
        #pragma omp atomic
        --live;
    }
};
int Count::live;
#pragma omp declare reduction(add: Count: omp_out.value+=omp_in.value) initializer(omp_priv(0,omp_orig.tag))
int main() {
    {
        Count c(0,3);
        #pragma omp parallel
        #pragma omp single
        #pragma omp taskgroup task_reduction(add:c)
        for(int i=0;i<13;++i) {
            #pragma omp task in_reduction(add:c)
            {
                c.value+=c.tag;
                #pragma omp task in_reduction(add:c)
                { c.value+=2*c.tag; }
            }
        }
        if(c.value!=117 || Count::live!=1) return 1;
    }
    return Count::live!=0;
}
CPP
for opt in -O0 -O3; do
    for lang in c cpp; do
        if [ "$lang" = c ]; then ref=$cc; mode=-std=gnu17; flags=; else
            ref=$host; mode=-std=gnu++23; flags=-fnative-cxx
            cp test.c test.cpp; cp submit.c submit.cpp
        fi
        for name in test submit; do
            "$ref" "$mode" -fopenmp "$opt" -c "$name.$lang" -o "$name.g.o"
            "$c" "$mode" -fopenmp $flags "$opt" -c "$name.$lang" -o "$name.f.o"
        done
        for a in f g; do for b in f g; do
            "$ref" -fopenmp "test.$a.o" "submit.$b.o" -o mixed
            timeout 12 ./mixed
        done; done
    done
    "$host" -std=c++23 -fopenmp "$opt" classes.cpp -o ref
    timeout 12 ./ref
    "$c" -fnative-cxx -std=c++23 -fopenmp "$opt" classes.cpp -o run
    timeout 12 ./run
done
for section in 'a[-1]' 'a[0:2][1:1]' 'a[1:1][3:3]' 'a[0:2][1:]'; do
    cat >bad.c <<EOF
void bad(void) {
    int a[3][4]={0};
    #pragma omp taskgroup task_reduction(+:$section)
    {}
}
EOF
    cp bad.c bad.cpp
    if "$cc" -std=gnu17 -fopenmp -c bad.c -o bad.o 2>err; then exit 1; fi
    if "$c" -std=gnu17 -fopenmp -c bad.c -o bad.o 2>err; then exit 1; fi
    grep -q 'OpenMP reduction section' err
    if "$host" -std=gnu++23 -fopenmp -c bad.cpp -o bad.o 2>err; then exit 1; fi
    if "$c" -fnative-cxx -std=gnu++23 -fopenmp -c bad.cpp -o bad.o 2>err; then exit 1; fi
    grep -q 'OpenMP reduction section' err
done
