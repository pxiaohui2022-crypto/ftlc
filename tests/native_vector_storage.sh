#!/bin/sh
# Over-aligned scalar arrays, growth guards and lookups must use
# host-backed storage even when their object layout stays private.
set -eu
export LC_ALL=C
c=$(realpath "$1")
host=${CXX:-g++}
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
cd "$d"
cat >grow.cpp <<'END'
#include <algorithm>
#include <cstdint>
#include <map>
#include <string>
#include <unordered_map>
#include <vector>
struct alignas(128) Row {double v[16];};
extern "C" int check(int n,int b){
    std::vector<Row> rows;
    for(int i=0;i<33;i++) {
        rows.emplace_back();
        if((uintptr_t)rows.data()%alignof(Row))return 1;
        rows.back().v[15]=i;
        if(rows.front().v[15]!=0)return 2;
    }
    std::vector<int> v(n,b);
    v.assign(2*n,b+3);
    v.resize(3*n,0);
    int sum=0;
    for(int a:v)sum+=a;
    if(sum!=2*n*(b+3))return 3;
    if(std::find(v.begin(),v.end(),0)!=v.begin()+2*n)return 4;
    if(std::find(v.begin(),v.end(),-1234)!=v.end())return 5;
    std::map<int,std::string> m;
    std::unordered_map<int,std::string> u;
    for(int i=0;i<10;i++)m[i]=u[i]="0123456789012345678901234567890123456789";
    if(m[3]!=u[1])return 6;
    u[1][22]='X';
    if(m[3]==u[1])return 7;
    if(!(m[3]<u[1]))return 9;
    std::unordered_map<std::string,int> index;index[m[3]]=44;
    if(index[m[3]]!=44)return 10;
    return 0;
}
extern "C" void reserve_large(unsigned long n) {
    std::vector<int> v;
    v.reserve(n);
}
END
cat >main.cpp <<'END'
#include <stdexcept>
extern "C" int check(int,int);
extern "C" void reserve_large(unsigned long);
int main(){
    for(int n:{13,64,81,512})if(int r=check(n,100))return r;
    try{reserve_large(~0ul);return 8;}catch(const std::length_error&){}
}
END
for opt in -O0 -O3; do
    for mode in -fnative-cxx -fmodules; do
        "$c" -std=c++26 -fopenmp "$mode" "$opt" -c grow.cpp -o grow.o
        "$host" -std=c++23 "$opt" grow.o main.cpp -fopenmp -o grow
        ./grow
    done
done
