#!/bin/sh
# VLA extents belong to the declaration, including bounds behind pointers.
set -eu
ulimit -c 0
c=$(realpath "$1")
host=${CC:-gcc}
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
cd "$d"
export OMP_DYNAMIC=false OMP_WAIT_POLICY=passive
cat >types.c <<'EOF'
static int calls;
static int width(int n) { ++calls; return n; }
static int sizes(int n) {
    calls=0;
    typedef int Row[width(n)];
    typedef Row Matrix[3];
    int arr[3][n];
    unsigned long total=0;
    ++n;
    #pragma omp parallel num_threads(2) default(none) shared(arr) reduction(+:total)
    { total=sizeof(Row)+sizeof(Matrix)+sizeof(arr)+sizeof(arr[0]); }
    if(calls!=1 || total!=2*8*9*sizeof(int)) return 1;
    int row_size=0;
    #pragma omp parallel num_threads(2) default(none) reduction(+:row_size)
    { row_size=sizeof(arr[0]); }
    return row_size!=2*9*sizeof(int);
}
static int pointers(int n) {
    int a[4][n];
    typedef int Row[n++];
    typedef Row* Ptr;
    Ptr p=a;
    Ptr* pp=&p;
    int bad=0;
    #pragma omp parallel num_threads(2) default(none) shared(pp) reduction(+:bad)
    {
        Ptr local=*pp;
        Row** other=pp;
        if(sizeof(**pp)!=9*sizeof(int) || sizeof(**other)!=9*sizeof(int)) bad++;
        if((char*)(*pp+1)-(char*)*pp!=9*sizeof(int)) bad++;
        if((char*)(local+1)-(char*)local!=9*sizeof(int)) bad++;
    }
    if(bad || n!=10) return 2;
    #pragma omp parallel num_threads(2) default(none) shared(pp)
    {
        #pragma omp single
        {
            #pragma omp task default(none) shared(pp)
            {
                Ptr q=(Row*)*pp;
                q[3][8]=sizeof(Row);
            }
            #pragma omp taskwait
        }
    }
    return a[3][8]!=9*sizeof(int) ? 3 : 0;
}
static int parameter(int n,int (**p)[width(n)]) {
    ++n;
    int bad=0;
    #pragma omp parallel num_threads(2) default(none) shared(p) reduction(+:bad)
    {
        if(sizeof(**p)!=9*sizeof(int)) bad++;
        if((char*)(*p+1)-(char*)*p!=9*sizeof(int)) bad++;
    }
    // sizeof a pointer is still an unevaluated operand.
    #pragma omp parallel num_threads(2) default(none) reduction(+:bad)
    { if(sizeof(p)!=sizeof(void*) || sizeof(*p)!=sizeof(void*)) bad++; }
    return bad || calls!=1 ? 4 : 0;
}
static int effects(int n) {
    typedef int Row[n++];
    Row arr[3];
    Row* p=arr;
    int size=0;
    #pragma omp parallel num_threads(1) default(none) shared(p,size)
    { size=sizeof(*p++); }
    return size!=9*sizeof(int) || p!=arr+1 || n!=10 ? 5 : 0;
}
int main(void) {
    int e=sizes(9);
    if(e) return e;
    e=pointers(9);
    if(e) return e;
    int a[4][9], (*p)[9]=a;
    calls=0;
    e=parameter(9,&p);
    if(e) return e;
    return effects(9);
}
EOF
for opt in -O0 -O3; do
    for compiler in "$host" "$c"; do
        "$compiler" -std=c17 -Werror -fopenmp "$opt" types.c -o run
        timeout 10s ./run
    done
done
reject() {
    cat >bad.c
    for compiler in "$host" "$c"; do
        if "$compiler" -std=c17 -fopenmp -c bad.c -o bad.o >bad.log 2>&1; then
            echo "$compiler accepted missing binding for $1" >&2
            exit 1
        fi
        grep -q 'error:' bad.log && grep -q "$1" bad.log || { cat bad.log; exit 1; }
    done
}
reject bound <<'EOF'
int f(int bound) {
    typedef int Row[bound];
    int sum=0;
    #pragma omp parallel default(none) reduction(+:sum)
    { sum=sizeof(Row)+bound; }
    return sum;
}
EOF
reject rows <<'EOF'
int f(int n,int (**rows)[n]) {
    int bad=0;
    #pragma omp parallel default(none) reduction(+:bad)
    { if(sizeof(**rows)!=9*sizeof(int)) bad++; }
    return bad;
}
EOF
reject outer <<'EOF'
int f(int outer) {
    typedef int Row[outer];
    int size=0;
    #pragma omp parallel default(none) shared(size,outer)
    {
        #pragma omp single
        {
            #pragma omp task default(none) shared(size)
            { size=sizeof(Row)+outer; }
        }
    }
    return size;
}
EOF
echo 'native C OpenMP VLA typedef, pointer stride and capture tests passed'
