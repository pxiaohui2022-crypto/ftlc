#!/bin/sh
set -eu
c=$(realpath "$1")
host=${CXX:-g++}
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
cd "$d"
cat >sort.cpp <<'EOF'
#include <algorithm>
void sort_values(double* a,int n) { std::sort(a,a+n); }
void by_key(int* a,int n,const int* k) {
    std::stable_sort(a,a+n,[&](int i,int j){return k[i]<k[j];});
}
namespace custom {
void stable_sort(int* a,int* b) { *a=77; }
}
void custom_call(int* a) { custom::stable_sort(a,a+1); }
EOF
cat >main.cpp <<'EOF'
#include <algorithm>
#include <cstddef>
void sort_values(double*,int);
void by_key(int*,int,const int*);
void custom_call(int*);
static bool fail;
extern "C" void* __real_malloc(std::size_t);
extern "C" void* __wrap_malloc(std::size_t n) {
    return fail ? nullptr : __real_malloc(n);
}
int main() {
    int marker=111; custom_call(&marker); if(marker!=77)return 1;
    for(int n : {0,1,2,16,17,531,1024}) {
        double data[1024],expected[1024];
        int keys[1024], indices[1024], order[1024];
        for(int i=0;i<n;++i) {
            data[i]=expected[i]=((i*1327+81)%521-260)*0.125;
            keys[i]=(i*19)%11;
            order[i]=i;
        }
        std::sort(expected,expected+n);
        sort_values(data,n);
        if(!std::equal(data,data+n,expected))return 2;
        std::stable_sort(order,order+n,[&](int i,int j){return keys[i]<keys[j];});
        for(int round=0;round<2;++round) {
            for(int i=0;i<n;++i)indices[i]=i;
            fail=round;
            by_key(indices,n,keys);
            fail=false;
            if(!std::equal(indices,indices+n,order))return 3;
        }
    }
}
EOF
for opt in -O0 -O3; do
    "$c" --native-link -fnative-cxx -std=c++23 "$opt" -c sort.cpp -o sort.o
    "$host" -std=c++23 "$opt" main.cpp sort.o -Wl,--wrap=malloc -o run
    ./run
done
echo 'native numeric sort tests passed'
