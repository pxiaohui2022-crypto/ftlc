#!/bin/sh
set -eu
ulimit -c 0
c=$(realpath "$1")
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
cd "$d"
export OMP_DYNAMIC=false OMP_WAIT_POLICY=passive
cat > control.cpp <<'EOF'
#include <cstddef>
#include <cstdio>
extern "C" int omp_get_thread_num();
extern "C" int omp_get_num_threads();
int check(int workers, int rows, int cols, int stride) {
    int a[512]={}, owners[512]={}, seen=0;
    // Check the actual partition against libgomp, not just the sum.
    #pragma omp parallel for num_threads(workers) schedule(static) reduction(|:seen)
    for (int i=1; i<rows*cols; i+=stride) {
        auto at = [&](int j) noexcept -> int { return j-i; };
        owners[i] = omp_get_thread_num()+1;
        seen |= 1 << omp_get_thread_num();
        for (int j=i; j<rows*cols && j<i+stride; ++j)
            a[j] = 10*omp_get_num_threads()+at(j);
    }
    if (seen != (1<<workers)-1) return 1;
    for (int j=1; j<rows*cols; ++j) {
        if (a[j] != 10*workers+(j-1)%stride) return 2;
        std::printf("%d,", owners[j]);
    }
    int count=0;
    #pragma omp parallel for num_threads(workers) schedule(dynamic,3) reduction(+:count)
    for (int r=0; r<static_cast<int>(rows); ++r)
        for (int j=0; j<cols; ++j)
            if ((r+j)%3==0) ++count;
            else if (j==r) count+=2;
            else count+=3;
    int expected=0;
    for (int r=0; r<rows; ++r)
        for (int j=0; j<cols; ++j)
            expected += (r+j)%3==0 ? 1 : j==r ? 2 : 3;
    if (count!=expected) return 3;
    int grid=0;
    #pragma omp parallel for collapse(2) schedule(static,1) num_threads(workers) reduction(+:grid)
    for (int x=-10; x<=rows; x+=3)
        for (int y=-5; y<cols*2; y+=stride)
            grid+=x*y;
    for (int x=-10; x<=rows; x+=3)
        for (int y=-5; y<cols*2; y+=stride)
            grid-=x*y;
    if (grid!=0) return 4;
    int total=0, team=0;
    #pragma omp parallel num_threads(workers)
    {
        int local=0;
        #pragma omp for schedule(static)
        for (int i=0; i<rows*cols; ++i)
            if(i%2) local+=i;
        #pragma omp critical
        {
            total += local;
            ++team;
        }
    }
    if (team!=workers || total!=(rows*cols/2)*(rows*cols/2)) return 5;
    int touched=0;
    #pragma omp parallel for num_threads(workers)
    for (int i=0; i<rows; ++i) {
        #pragma omp critical
        { ++touched; }
    }
    if (touched!=rows) return 6;
    constexpr std::size_t block=13;
    int blocks=0;
    #pragma omp parallel for num_threads(workers) schedule(dynamic,2) reduction(+:blocks)
    for (std::size_t i=0; i<313; i+=block) blocks+=int(i);
    if (blocks!=3900) return 7;
    std::printf(" %d %d %d\n", seen, count, total);
    return 0;
}
int main() {
    for (int n=1; n<=4; ++n)
        if (check(n,17,19,7) || check(n,11,8,3)) return 1;
}
EOF
"${CXX:-g++}" -std=c++23 -fopenmp -O3 control.cpp -o ref
./ref >expected
for opt in -O0 -O3; do
    "$c" --native-link -fopenmp -std=c++23 "$opt" control.cpp -o run
    nm -D run | grep -q GOMP_parallel
    nm -D run | grep -q GOMP_critical_start
    ./run >actual
    cmp expected actual
done
reject() {
    printf 'int main(){ int n=9;\n#pragma omp parallel for\n%s\n}\n' "$1" >bad.cpp
    if "$c" --native-link -fopenmp -std=c++23 -c bad.cpp -o bad.o 2>err; then
        cat bad.cpp >&2
        exit 1
    fi
    grep -q "error: .*$2" err || { cat err >&2; exit 1; }
}
reject 'for(int i=0;i<n;++i) { auto f=[&](){return i;}; return f(); }' 'control flow'
reject 'for(int i=0;i<n;++i) { for(int j=0;j<n;++j) if(j==i) break; break; }' 'control flow'
reject 'for(int i=0;i<n;++i) if(i) throw 1;' 'exception may escape OpenMP'
reject 'for(int i=0;i<n;++i) { try { throw 1; } catch(double) {} }' 'exception may escape OpenMP'
reject 'for(int i=0;i<n;++i) { try { throw 1; } catch(...) { throw; } }' 'exception may escape OpenMP'
reject 'for(int i=0;i<n;i+=0) {}' 'positive OpenMP step'
reject 'for(int i=0;i<n;i+=i+1) {}' 'loop-invariant'
reject 'for(int i=0;i<n && n!=3;++i) {}' 'canonical OpenMP'
reject 'for(int i=0;i<n<12;++i) {}' 'canonical OpenMP'
echo 'native OpenMP structured control flow tests passed'
