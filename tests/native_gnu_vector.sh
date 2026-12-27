#!/bin/sh
set -eu
c=$(realpath "$1")
host=${CXX:-g++}
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
cd "$d"
cat >vector.h <<'EOF'
#include <vector>
namespace samples {
using Row = std::vector<double>;
struct Table { Row alpha; Row beta; };
Table add(const Table&, const Table&);
Row grow(Row, double);
void append(Row&,double);
Row make(int);
}
EOF
cat >lib.cpp <<'EOF'
#include "vector.h"
namespace samples {
Table add(const Table& a,const Table& b) {
    Table t{a.alpha,Row(a.beta.size())};
    for(unsigned long i=0;i<t.beta.size();++i)t.beta[i]=a.beta[i]+b.beta[i];
    return t;
}
Row grow(Row a,double x){a.push_back(x);return a;}
void append(Row& a,double x){a.push_back(x);}
Row make(int n){return Row(n,2.0);}
}
EOF
cat >main.cpp <<'EOF'
#include "vector.h"
int main(){
 using namespace samples;
 Table a{{1,2},{3,4}},b{{2,3},{-1,4}};
 Table c=add(a,b);
 if(c.alpha.size()!=2 || c.beta.size()!=2 || c.beta[0]!=2 || c.beta[1]!=8 || c.alpha.data()==a.alpha.data())return 1;
 Row d=make(5);
 if(d.size()!=5 || d[4]!=2)return 2;
 append(d,7);
 if(d.size()!=6 || d[5]!=7)return 3;
 auto e=grow(d,8);
 if(d.size()!=6 || e.size()!=7 || e[6]!=8)return 4;
 auto f=grow(static_cast<Row&&>(e),9);
 if(!e.empty() || f.size()!=8 || f[7]!=9)return 5;
 return 0;
}
EOF
cat >throws.cpp <<'EOF'
#include "vector.h"
double checked(const samples::Row& a, unsigned long i){return a.at(i);}
void force_length(samples::Row& a){a.reserve(a.max_size()+1);}
EOF
cat >caught.cpp <<'EOF'
#include "vector.h"
#include <stdexcept>
double checked(const samples::Row&, unsigned long);
void force_length(samples::Row&);
int main(){
 samples::Row a{1,2,3};
 if (checked(a,2)!=3) return 1;
 try { checked(a,3); return 2; } catch(const std::out_of_range&) {}
 try { force_length(a); return 3; } catch(const std::length_error&) {}
 return a.size()!=3 || a[2]!=3;
}
EOF
cat >sort.cpp <<'EOF'
#include <algorithm>
void sort_values(double* a,int n) { std::sort(a,a+n); }
EOF
cat >stable.cpp <<'EOF'
#include <algorithm>
void by_key(int* a,int n,const int* k) {std::stable_sort(a,a+n,[&](int i,int j){return k[i]<k[j];});}
EOF

cat >order.cpp <<'EOF'
void sort_values(double*,int);
void by_key(int*,int,const int*);
int main(){
    double x[]={4,1,0,2,3};
    sort_values(x,5);
    for(int j=0;j<5;++j)if(x[j]!=j)return 1;
    int k[257],a[257];
    for(int j=0;j<257;++j){ k[j]=j%11; a[j]=j; }
    by_key(a,257,k);
    int n=0;
    for(int j=0;j<11;++j)for(int i=j;i<257;i+=11)if(a[n++]!=i)return 2;
}
EOF
for opt in -O0 -O3; do
    for src in lib main throws sort stable; do
        "$c" --native-link -fnative-cxx -fgnu-vector-abi -std=c++23 "$opt" -c "$src.cpp" -o "$src.o"
    done
    "$host" -std=c++23 "$opt" main.cpp lib.o -o from_host
    ./from_host
    "$host" -std=c++23 "$opt" main.o lib.cpp -o to_host
    ./to_host
    "$host" -std=c++23 "$opt" caught.cpp throws.o -o bounds
    ./bounds
    "$host" -std=c++23 "$opt" order.cpp sort.o stable.o -o order
    ./order
done
echo 'GNU vector ABI and sorting tests passed'
