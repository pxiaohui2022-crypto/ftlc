#!/bin/sh
set -eu
c=$(realpath "$1")
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
cd "$d"
export OMP_DYNAMIC=false OMP_WAIT_POLICY=passive
cat > dynamic.cpp <<'EOF'
extern "C" int omp_get_thread_num();
extern "C" int omp_get_num_threads();
using U = unsigned long long;
int hits[4099], owners[4099], salt;
int check(int n, int nt) {
    for (int i=0; i<4099; ++i) {
        owners[i] = 0;
        hits[i] = 0;
    }
    int lo = -13, last = lo+n-1, total = 5;
    #pragma omp parallel for schedule(dynamic,7) num_threads(nt) reduction(+:total)
    for (int i=lo; i<=last; ++i) {
        int k = i-lo;
        if (k==0 && n>100)
            for (int j=0; j<4096; ++j)
                __atomic_fetch_add(&salt, 1, 0);
        __atomic_fetch_add(&hits[k+1], 1, 0);
        __atomic_fetch_add(&owners[k+1], omp_get_thread_num()+1, 0);
        if (k%2==0) continue;
        total += k;
    }
    if (total != 5 + (n/2)*(n/2)) return 1;
    for (int k=0; k<4099; ++k)
        if (hits[k] != (k>0 && k<=n)) return 2;
    for (int k=1; k<=n; ++k)
        if (owners[k]<1 || owners[k]>nt || owners[k]!=owners[1+(k-1)/7*7])
            return 3;
    return 0;
}
int main() {
    for (int nt=1; nt<=4; ++nt) {
        for (int n=0; n<=119; ++n)
            if (check(n,nt)) return 1;
        if (check(4097,nt)) return 2;
    }
    U top = ~0ULL-1, first = top-1024;
    int sum = 0;
    #pragma omp parallel for schedule(dynamic) num_threads(4) reduction(+:sum)
    for (U i=first; i<=top; ++i) sum += (int)(i-first);
    if (sum!=524800) return 3;
    int serial = 0;
    #pragma omp parallel for schedule(dynamic,9223372036854775807) if(0) reduction(+:serial)
    for (int i=0; i<43; ++i) serial += omp_get_num_threads();
    return serial != 43;
}
EOF
g++ -std=c++23 -fopenmp -O3 dynamic.cpp -o ref
./ref
for opt in -O0 -O3; do
    "$c" --native-link -fopenmp -std=c++23 "$opt" dynamic.cpp -o run
    ./run
done
echo 'native OpenMP dynamic loop tests passed'
