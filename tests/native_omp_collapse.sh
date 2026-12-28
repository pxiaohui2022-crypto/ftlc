#!/bin/sh
set -eu
cc=$(realpath "$1")
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
cd "$tmp"
export OMP_DYNAMIC=false
cat > grid.cpp <<'EOF'
#include <cstdint>
extern "C" int omp_get_thread_num();
extern "C" int omp_get_num_threads();
template<class T> struct Iter {
    T *p;
    Iter(T* q):p(q){}
    int operator-(Iter b)const{return p-b.p;}
    Iter operator+(long n)const{return Iter(p+n);}
    Iter& operator++(){++p;return *this;}
    Iter& operator+=(long n){p+=n;return *this;}
    bool operator<(Iter b)const{return p<b.p;}
    T& operator*()const{return *p;}
};
int grid(int lo, int hi, int first, int last) {
    int a[256]{}, owners[256]{};
    int cols = last - first + 1;
    int total = 0;
    using Index = std::int64_t;
    #pragma omp parallel for collapse(2) schedule(static) reduction(+:total)
    for (Index r=lo; r<hi; ++r)
        for (int c=first; c<=last; c++) {
            if (r == c) continue;
            ++a[(r-lo)*cols+c-first];
            total += 2*r+c;
        }
    #pragma omp parallel for schedule(dynamic,3) collapse(2)
    for (int r=lo; r<hi; r++)
        for (int c=first; c<=last; ++c)
            for (int k=0; k<2; ++k) a[(r-lo)*cols+c-first]+=2;
    #pragma omp parallel for collapse(2) schedule(dynamic)
    for (int r=lo; r<hi; ++r)
        for (int c=first; c<=last; ++c) a[(r-lo)*cols+c-first]+=8;
    #pragma omp parallel
    {
        #pragma omp for collapse(2) schedule(static,1)
        for (int r=lo; r<hi; ++r)
            for (int c=first; c<=last; ++c) {
                int i=(r-lo)*cols+c-first;
                owners[i] = 1 + omp_get_thread_num() - i%omp_get_num_threads();
            }
    }
    int n=0;
    for (int r=lo; r<hi; ++r)
        for (int c=first; c<=last; ++c) {
            if (owners[n]!=1 || a[n]!=12+(r!=c)) return 1;
            if (r!=c) total -= 2*r+c;
            ++n;
        }
    return total!=0 || a[n]!=0 || owners[n]!=0;
}
// Rows of varying widths can span several workers.
int triangle(int n, int team) {
    int a[1000]{}, b[1000]{}, owners[1000]{};
    int total=0;
    #pragma omp parallel for collapse(3) num_threads(team) reduction(+:total)
    for (int i=0; i<n; ++i)
        for (int j=0; j<=i; ++j)
            for (int k=j; k>=0; --k) {
                int id=i*100+j*10+k;
                ++a[id];
                owners[id]=omp_get_thread_num();
                ++total;
            }
    if (total != n*(n+1)*(n+2)/6) return 1;
    int at=0;
    for (int i=0; i<n; ++i) for (int j=0; j<=i; ++j) for (int k=j; k>=0; --k) {
        int id=i*100+j*10+k;
        int q=total/team, r=total%team;
        int worker=at<(q+1)*r ? at/(q+1) : r+(at-(q+1)*r)/q;
        if (a[id]!=1 || owners[id]!=worker) return 2;
        ++at;
    }
    #pragma omp parallel for collapse(3) num_threads(team)
    for (int i=n-1; i>=0; --i) {
        for (int j=i; j<n; ++j) {
            for (int k=0; k<3; ++k) b[i*100+j*10+k]++;
        }
    }
    for (int i=0; i<n; ++i) for (int j=0; j<n; ++j) for (int k=0; k<3; ++k)
        if (b[i*100+j*10+k] != (j>=i)) return 3;
    return 0;
}
int main() {
    int a[16]{};
    #pragma omp parallel for
    for(Iter<int> it=Iter<int>(a);it<Iter<int>(a+16);++it)*it=1;
    for(int v:a)if(v!=1)return 5;
    int x=-1,y=-1,last=-1,n=0;
    #pragma omp parallel
    #pragma omp single
    {
        #pragma omp taskloop collapse(2) lastprivate(x,y,last) reduction(+:n)
        for(x=1;x<9;++x)
            for(y=2*x + -1;y>=x;--y){
                last=100*x+y;
                ++n;
                if(y==x)continue;
            }
    }
    if(n!=36 || x!=9 || y!=7 || last!=808)return 6;
    for (int team=1; team<=4; ++team)
        for (int n=0; n<=10; ++n) if (triangle(n,team)) return 4;
    return grid(-8,9,-4,8) || grid(-1,0,0,0) || grid(1,1,1,4)
        || grid(0,2,2,1) || grid(8,3,6,1);
}
EOF
for c in gcc ft0 ft3; do
    case $c in
        gcc) set -- g++ -O3 ;;
        ft0) set -- "$cc" --native-link -O0 ;;
        ft3) set -- "$cc" --native-link -O3 ;;
    esac
    "$@" -fopenmp -std=c++23 grid.cpp -o grid
    for t in 1 2 4; do OMP_NUM_THREADS=$t ./grid; done
done
for inner in 'for(int j=i*i;j<3;j++){}' 'for(int j=0;j<i*i;j++){}' \
             'for(int j=0;j<=i;j+=2){}' \
             'for(long j=0;j<i;++j){}' 'for(int j=0;j<3;j+=i){}' \
             'for(int j=0;j<3;j++){break;}' '++x;'; do
    printf 'int main(){int x=0;\n#pragma omp parallel for collapse(2)\nfor(int i=0;i<3;i++) %s\n}\n' "$inner" > bad.cpp
    if "$cc" --native-link -fopenmp -c bad.cpp -o bad.o 2>err; then exit 1; fi
    grep -q OpenMP err
done
for policy in 'grainsize(3)' 'num_tasks(2)'; do
    printf 'void f(){\n#pragma omp taskloop collapse(2) %s\nfor(int i=0;i<5;i++)for(int j=0;j<i;j++){}\n}\n' "$policy" >bad.cpp
    if "$cc" --native-link -fopenmp -c bad.cpp -o bad.o 2>err; then exit 1; fi
    grep -q OpenMP err
done
echo 'native OpenMP collapse tests passed'
