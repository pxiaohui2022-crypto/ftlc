#!/bin/sh
set -eu
c=$(realpath "$1")
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
cd "$d"
export OMP_DYNAMIC=false OMP_WAIT_POLICY=passive
cat > index.c <<'EOF'
static void visit(int *a) {
    int i, j;
    #pragma omp for simd schedule(static,4)
    for (i=0; i<63; ++i) a[i] += i+1;
    #pragma omp for simd collapse(2)
    for (i=0; i<7; ++i)
        for (j=0; j<9; ++j) a[9*i+j] += 100;
}
int main(void) {
    int a[64] = {0};
    #pragma omp parallel
    visit(a);
    for (int i=0; i<63; ++i) if (a[i] != i+101) return 1;
    return a[63];
}
EOF
cat > bad.c <<'EOF'
void f(int *a) {
    int x;
    #pragma omp for simd lastprivate(x)
    for (int i=0; i<10; ++i) x=a[i];
}
EOF
for lang in c c++; do
    "$c" -O2 -fopenmp -x "$lang" index.c -o index
    for n in 1 3 5; do OMP_NUM_THREADS=$n ./index; done
    if "$c" -fopenmp -x "$lang" -c bad.c -o bad.o 2>err; then exit 1; fi
    grep -q 'private in outer context' err
done
echo 'native OpenMP orphaned for simd index tests passed'
