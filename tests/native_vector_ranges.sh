#!/bin/sh
set -eu
c=$(realpath "$1")
host=${CXX:-g++}
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
cd "$d"
cat >compare.cpp <<'EOF'
#include <vector>
int main(){
    std::vector<double> a{1.,0.}, b{1.,-0.}, c{1.}, d{2.,0.};
    if(a!=b || a==c || a==d || !(a==b))return 1;
    volatile double zero=0.;
    a[0]=zero/zero;
    return a==a || !(a!=a);
}
EOF
for opt in -O0 -O3; do
    "$c" --native-link -fnative-cxx -fgnu-vector-abi "$opt" compare.cpp -o compare
    ./compare
done
cat >api.h <<'EOF'
#include <vector>
using Row=std::vector<double>;
Row copy_range(const double*,const double*);
void exchange(Row&,Row&);
void fill(Row&,unsigned long);
void replace(Row&,const double*,const double*);
void repeat(Row&,unsigned long);
int exercise();
EOF
cat >ops.cpp <<'EOF'
#include "api.h"
Row copy_range(const double* a,const double* b){return Row(a,b);}
void exchange(Row& a,Row& b){a.swap(b);}
void fill(Row& a,unsigned long n){a.assign(n,a.back());}
void replace(Row& a,const double* p,const double* q){a.assign(p,q);}
void repeat(Row& a,unsigned long n){a.insert(a.begin()+1,n,a.back());}
int exercise(){
    double data[]={1.,2.,3.,4.};
    Row a(data,data+4);
    if(a.size()!=4 || a.back()!=4 || a.data()==data)return 1;
    a.assign(data+1,data+3);
    if(a.size()!=2 || a[0]!=2 || a[1]!=3)return 2;
    a.assign({7.,8.});
    if(a.size()!=2 || a[0]!=7 || a[1]!=8)return 3;
    a={3.,5.};
    if(a.size()!=2 || a[0]!=3 || a[1]!=5)return 4;
    auto pos=a.emplace(a.begin(),a.back());
    if(pos!=a.begin() || a.front()!=5 || a[1]!=3)return 5;
    double& x=a.emplace_back(a.front());
    if(&x!=&a.back() || x!=5)return 6;
    if(a.emplace_back()!=0 || a.back()!=0)return 7;
    a.clear();
    a.shrink_to_fit();
    if(!a.empty())return 8;
    std::vector<int> ints(0,0);
    ints.assign(0,0);
    ints.insert(ints.begin(),0,0);
    if(!ints.empty())return 9;
    ints.assign(3,11);
    if(ints.size()!=3 || ints[2]!=11)return 10;
    Row from_null((const double*)nullptr,(const double*)nullptr);
    from_null.assign((double*)nullptr,(double*)nullptr);
    if(!from_null.empty())return 26;
    auto inserted=from_null.insert(from_null.begin(),data,data+4);
    if(inserted!=from_null.begin() || from_null.size()!=4 || from_null[2]!=3)return 27;
    auto same=from_null.insert(from_null.begin()+1,data,data);
    if(same!=from_null.begin()+1 || from_null.size()!=4)return 28;
    return 0;
}
EOF
cat >host.cpp <<'EOF'
#include "api.h"
#include <cstdlib>
#include <new>
#include <stdexcept>
static bool fail;
void* operator new(unsigned long bytes) {
    if(!fail)if(void* p=std::malloc(bytes?bytes:1))return p;
    throw std::bad_alloc();
}
void operator delete(void* p) noexcept {std::free(p);}
void operator delete(void* p,unsigned long) noexcept {std::free(p);}
int main(){
    int rc=exercise();
    if(rc)return rc;
    const double data[]={5.,6.,7.,8.,9.,10.,11.,12.};
    auto a=copy_range(data+1,data+3);
    if(a.size()!=2 || a[0]!=6 || a[1]!=7 || a.data()==data+1)return 11;
    auto b=copy_range(data,data);
    if(!b.empty())return 12;
    b.reserve(64);
    double* p=a.data();
    double* q=b.data();
    auto cap=b.capacity();
    exchange(a,a);
    if(a.data()!=p || a.size()!=2)return 13;
    exchange(a,b);
    if(a.data()!=q || b.data()!=p || b.size()!=2 || a.capacity()!=cap)return 14;
    replace(a,data,data+8);
    if(a.data()!=q || a.capacity()!=cap || a[7]!=12)return 15;
    replace(a,data,data);
    if(a.data()!=q || !a.empty() || a.capacity()!=cap)return 16;
    for(int i=0;i<3;++i){
        fail=true;
        try {
            if(i==0)fill(b,128);
            if(i==1)replace(b,data,data+8);
            if(i==2)repeat(b,128);
            return 17;
        } catch(const std::bad_alloc&) {fail=false;}
        if(b.data()!=p || b.size()!=2 || b[0]!=6 || b[1]!=7)return 18;
    }
    try {fill(b,b.max_size()+1);return 19;}catch(const std::length_error&){}
    try {repeat(b,b.max_size());return 20;}catch(const std::length_error&){}
    if(b.data()!=p || b.size()!=2 || b[0]!=6 || b[1]!=7)return 21;
    repeat(b,9);
    if(b.size()!=11 || b[0]!=6)return 22;
    for(int i=1;i<11;++i)if(b[i]!=7)return 23;
    fill(b,100);
    for(int i=0;i<100;++i)if(b.at(i)!=7)return 24;
    auto c=b.capacity();
    fill(b,0);
    if(!b.empty() || b.capacity()!=c)return 25;
}
EOF
for opt in -O0 -O3; do
    "$c" --native-link -fnative-cxx -std=c++23 -fgnu-vector-abi "$opt" -c ops.cpp -o ops.o
    "$host" -std=c++23 "$opt" host.cpp ops.o -o run
    ./run
    "$host" -std=c++23 "$opt" host.cpp ops.cpp -o ref
    ./ref
done
echo 'native vector range and capacity tests passed'
