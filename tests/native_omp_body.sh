#!/bin/sh
set -eu
c=$(realpath "$1")
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
cd "$d"
export OMP_NUM_THREADS=3 OMP_DYNAMIC=false
cat > nested.cpp <<'EOF'
int main() {
    int a[77] = {};
    int rows = 7, cols = 11, total = 3;
    #pragma omp parallel for schedule(static) reduction(+:total)
    for (int r=0; r<rows; ++r)
        for (int c=0; c<(cols-1)+1; ++c)
            total += r+c;
    if (total != 619) return 1;
    #pragma omp parallel for schedule(dynamic, 2)
    for (int r=0; r<rows; ++r)
        for (int k=0; k<2; ++k)
            for (int c=0; c<cols; ++c) {
                if (c>r) break;
                a[r*cols+c] += k+1;
            }
    for (int i=0; i<77; ++i)
        if (a[i] != (i%cols <= i/cols ? 3 : 0)) return 2;
    #pragma omp parallel
    {
        #pragma omp for schedule(static)
        for (int r=0; r<rows; ++r)
            for (int c=0; c<cols; ++c)
                ++a[r*cols+c];
        #pragma omp single
        { ++total; }
    }
    for (int i=0; i<77; ++i)
        if (a[i] != (i%cols <= i/cols ? 4 : 1)) return 3;
    return total != 620;
}
EOF
g++ -std=c++23 -fopenmp -O3 nested.cpp -o ref
./ref
for opt in -O0 -O3; do
    "$c" --native-link -fopenmp -std=c++23 "$opt" nested.cpp -o run
    ./run
done
for body in 'for (int j=0; j<2; ++j) { return j; }' \
            'for (int j=0; j<2; ++j) { goto done; }' \
            'for (int j=0; j<2; ++j) { throw 1; }' \
            'for (int j=0; j<2; ++j' \
            'for (int j=0; j<2; ++j)'; do
    printf 'int main(){\n#pragma omp parallel for\nfor(int i=0;i<2;++i) %s\n}\n' "$body" > bad.cpp
    if "$c" --native-link -fopenmp bad.cpp -o bad 2>err; then exit 1; fi
    grep -q OpenMP err
done
echo 'native OpenMP nested loop tests passed'
