#!/bin/sh
set -eu
c=$(realpath "$1")
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
cd "$d"
export OMP_DYNAMIC=false OMP_WAIT_POLICY=passive
cat > count.c <<'EOF'
static void visit(short *a, int width) {
    short (*first)[width] = (short (*)[width]) a;
    short (*stop)[width] = (short (*)[width]) (a+5*width);
    short (*p)[width];
    #pragma omp for
    for (p=first; p!=stop; ++p) ++*(*p);
}
static int stride(int width) {
    short a[100];
    short (*first)[width] = (short (*)[width]) a;
    short (*stop)[width] = (short (*)[width]) (a+5*width);
    short (*p)[width];
    int sum=0, count=0;
    ++width;
    #pragma omp parallel for reduction(+:sum,count)
    for (p=first; p<stop; ++p) {
        sum+=(short*)p-a;
        ++count;
    }
    return sum!=10*(width-1) || count!=5;
}
int main(void) {
    short a[100] = {0};
    volatile int width = 7;
    if (stride(width) || stride(width+3)) return 2;
    #pragma omp parallel
    visit(a,width);
    for (int i=0; i<100; ++i)
        if (a[i] != (i<35 && i%7==0)) return 1;
    unsigned long long n=0;
    #pragma omp parallel for collapse(2) reduction(+:n)
    for (long long i=0; i<5; ++i)
        for (long long j=10; j<0; --j) ++n;
    #pragma omp parallel for reduction(+:n)
    for (long long i=4; i!=24; i-=17-18) n+=i;
    #pragma omp parallel for reduction(+:n)
    for (unsigned long long i=9223372036854775819ULL; i!=9223372036854775799ULL; i-=3-2) ++n;
    return n != 290;
}
EOF
for lang in c c++; do
    "$c" -O2 -fopenmp -x "$lang" count.c -o count
    for n in 1 3 6; do OMP_NUM_THREADS=$n ./count; done
    for loop in 'i=0;i<3;--i' 'i=0;i!=20;i+=4-2' 'i=0;i!=12;i+=n'; do
        printf 'void f(int n){\n#pragma omp parallel for\nfor(int %s){}\n}\n' "$loop" >bad.c
        if "$c" -fopenmp -x "$lang" -c bad.c -o bad.o 2>err; then
            cat bad.c >&2
            exit 1
        fi
        grep -q 'error:' err
    done
done
echo 'native OpenMP loop count tests passed'
