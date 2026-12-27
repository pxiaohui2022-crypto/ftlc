#!/bin/sh
set -eu
c=$(realpath "$1")
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
cd "$d"
export OMP_DYNAMIC=false OMP_WAIT_POLICY=passive
cat > iterations.cpp <<'EOF'
extern "C" int omp_get_thread_num();
int check(int team, int n, int stride) {
    int hits[256]{}, owners[256]{};
    unsigned long long top=~0ULL-2;
    long long index=-5;
    #pragma omp parallel for num_threads(team) schedule(static,3)
    for (index=n-1; 0<=index; index-=stride) {
        hits[index]++;
        owners[index]=omp_get_thread_num()+1;
    }
    #pragma omp parallel for num_threads(team) schedule(guided,3)
    for (unsigned long long j=top; j>top-n; j=j-stride) hits[n-1-(top-j)]+=2;
    #pragma omp parallel for num_threads(team) schedule(dynamic,2)
    for (auto j=n-1; j>=0; j+=-stride) hits[j]+=4;
    #pragma omp parallel for num_threads(team) schedule(static,1)
    for (int j=n-1; j>=0; j=j-2+1) hits[j]+=8;
    #pragma omp parallel for num_threads(team)
    for (int* p=hits; p!=hits+n; ++p) *p+=16;
    #pragma omp parallel for num_threads(team) collapse(1)
    for (auto* p=hits+n; p>hits; --p) p[-1]+=32;
    #pragma omp parallel for num_threads(team)
    for (unsigned short j=0; n>j; j=stride+j) hits[j]+=64;
    for (int j=0; j<n; ++j) {
        int delta=n-1-j;
        if (hits[j]!=56+7*(delta%stride==0)+64*(j%stride==0)) return 1;
        if (owners[j]!=(delta%stride?0:1+delta/stride/3%team)) return 2;
    }
    if (hits[n] || owners[n]) return 3;
    return 0;
}
int main() {
    for (int team=1; team<=4; ++team)
        for (int n=0; n<=130; n=n*2+1)
            if (int r=check(team,n,1+n%5)) return r;
    int m[72]={};
    #pragma omp parallel for collapse(4) schedule(static,2) num_threads(3)
    for (int i=1; i>=0; --i)
        for (long j=2; j<8; j+=2)
            for (int k=-1; k<=2; ++k)
                for (int l=0; l!=3; l++) {
                    int at=(((1-i)*3+(j-2)/2)*4+k+1)*3+l;
                    m[at]=omp_get_thread_num()+1;
                }
    for (int i=0; i<72; ++i) if (m[i]!=1+i/2%3) return 4;
    constexpr int step=-1;
    enum { span=2 };
    int a[64]={};
    #pragma omp parallel for num_threads(3) schedule(dynamic,span)
    for (int i=63; i!=-1; i+=step) ++a[i];
    #pragma omp parallel for num_threads(3)
    for (int i=0; i<64; i=1+i+1) a[i]+=2;
    for (int i=0; i<64; ++i) if (a[i]!=(i%2==0?3:1)) return 5;
    return 0;
}
EOF
cat > vector.cpp <<'EOF'
#include <vector>
void update(std::vector<int>& a) {
    #pragma omp parallel for num_threads(3) schedule(dynamic,2)
    for (auto p=a.begin(); p!=a.end(); ++p) ++*p;
}
EOF
cat > host.cpp <<'EOF'
#include <vector>
void update(std::vector<int>&);
int main() {
    std::vector<int> a(79,0);
    update(a);
    for (int v : a) if (v!=1) return 1;
}
EOF
host=${CXX:-g++}
"$host" -std=c++23 -fopenmp -O3 iterations.cpp -o ref
./ref
"$host" -std=c++23 -fopenmp -O3 vector.cpp host.cpp -o vec_ref
./vec_ref
for opt in -O0 -O3; do
    "$c" --native-link -std=c++23 -fopenmp "$opt" iterations.cpp -o run
    ./run
    "$c" --native-link -fnative-cxx -fgnu-vector-abi -std=c++23 -fopenmp "$opt" -c vector.cpp -o vector.o
    "$host" -std=c++23 -fopenmp -O3 vector.o host.cpp -o vec
    ./vec
done
for bad in 'int i=0;i<9;--i' 'int i=0;i!=8;i+=2' 'double i=0;i<9;++i' \
    'int i=0;i<9.0;++i' 'int i=0;i<9;i+=1.5' 'int i=0;i<=i+1;++i'; do
    printf 'int main(){\n#pragma omp parallel for\nfor(%s){}\n}\n' "$bad" >bad.cpp
    if "$c" --native-link -std=c++23 -fopenmp -c bad.cpp -o bad.o 2>err; then
        echo "unexpected success for $bad" >&2; exit 1
    fi
    grep -q OpenMP err || { cat err >&2; exit 1; }
done
echo 'native OpenMP iteration tests passed'
