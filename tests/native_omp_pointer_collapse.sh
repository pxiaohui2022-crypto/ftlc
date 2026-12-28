#!/bin/sh
set -eu
cc=$(realpath "$1")
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
cd "$tmp"
export OMP_DYNAMIC=false
cat > ptr.c <<'EOF'
int main(void) {
    static short a[40] = {0};
    int visits[12][16] = {{0}};
    int n = 0, width = 2;
    short *i, *j;
    #pragma omp parallel for
    for (short *p = &a[4]; &a[31] >= p; p = 3 + p)
        ++*p;
    #pragma omp parallel for collapse(2) reduction(+:n) lastprivate(i,j)
    for (i = &a[1]; i < &a[11]; ++i)
        for (j = i + width + 1; j > &a[4]; --j) {
            ++visits[i-a][j-a];
            ++n;
        }
    if (n != 45 || i != &a[11] || j != &a[4]) return 1;
    for (int x = 0; x < 40; ++x)
        if (a[x] != (x >= 4 && x <= 31 && x % 3 == 1)) return 2;
    for (int x = 0; x < 12; ++x)
        for (int y = 0; y < 16; ++y)
            if (visits[x][y] != (x >= 1 && x <= 10 && y > 4 && y <= x+3)) return 3;
    return 0;
}
EOF
for lang in c c++; do
    "$cc" --native-link -fopenmp -O2 -x "$lang" ptr.c -o ptr
    for n in 1 2 5; do OMP_NUM_THREADS=$n ./ptr; done
    cat > bad.c <<'EOF'
void f(void) {
    int a[16];
    #pragma omp parallel for collapse(2)
    for (int *p = a; p < &a[8]; ++p)
        for (int *q = p + 1; q < p + p; ++q) {}
}
EOF
    if "$cc" --native-link -fopenmp -x "$lang" -c bad.c -o bad.o 2>err; then exit 1; fi
    grep -q 'affine OpenMP' err
done
echo 'native OpenMP pointer collapse tests passed'
