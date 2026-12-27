#!/bin/sh
set -eu
c=$(realpath "$1")
host=${CXX:-g++}
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
cd "$d"
cat >api.cpp <<'EOF'
#include <string>
#include <vector>
#include <iterator>
extern "C" void record(int);
extern "C" void fail_next();
extern "C" int read_item(int);
struct Guard { int id; ~Guard(){record(id);} };
using Row=std::vector<double>;
struct Input {
    using iterator_category = std::input_iterator_tag;
    using value_type = int;
    using reference = int;
    using pointer = void;
    using difference_type = long;
    int i;
    int operator*() const {return read_item(i);}
    Input& operator++() {++i;return *this;}
    Input operator++(int) {Input prev=*this;++i;return prev;}
    bool operator!=(Input other) const {return i!=other.i;}
    bool operator==(Input other) const {return i==other.i;}
};
int range_check(int end){
    Row r(Input{0},Input{end});
    if (r.size()!=4 || r[3]!=8.) return 1;
    r.assign(Input{1},Input{3});
    r.insert(r.begin()+1,Input{0},Input{2});
    return r.size()!=4 || r[0]!=6. || r[1]!=5. || r[2]!=6. || r[3]!=7.;
}
void checked(int n){
    Guard a{1};
    Row r(40,2.);
    std::string s(50,'x');
    Guard b{2};
    if(n==1)r.at(r.size())=0;
    if(n==2)r.reserve(r.max_size()+1);
    if(n==3)s.reserve(~0ul);
    if(n==4){fail_next();r.push_back(r.back());}
    if(n==5){fail_next();s.append(s);}
    if(n==6){fail_next();Row copy(r);}
    if(n==7){fail_next();std::string copy(s);}
}
int local(Row& v,std::string& s,int n){
    Guard a{1};
    try {
        Guard b{2};
        if(n==1)return (int)v.at(v.size());
        if(n==2)s.resize(~0ul);
        return (int)v.at(0);
    }
    catch(...) {Guard g{3};return 42;}
}
EOF
cat >main.cpp <<'EOF'
#include <cstdlib>
#include <new>
#include <stdexcept>
#include <string>
#include <vector>
void checked(int);
int range_check(int);
extern "C" int read_item(int i){if(i==4)throw 42;return i+5;}
int local(std::vector<double>&,std::string&,int);
static int trace, live;
static bool fail;
extern "C" void record(int x){ trace=trace*10+x+4*std::uncaught_exceptions(); }
extern "C" void fail_next(){fail=true;}
void* operator new(unsigned long n) {
    if(fail){fail=false;throw std::bad_alloc();}
    void* p=std::malloc(n?n:1);
    if(!p)throw std::bad_alloc();
    ++live;
    return p;
}
void operator delete(void* p) noexcept {if(p){--live;std::free(p);}}
void operator delete(void* p,unsigned long) noexcept {::operator delete(p);}
int main(){
    int baseline=live;
    if(range_check(4) || live!=baseline)return 20;
    try {range_check(5);return 21;} catch(int i) {if(i!=42)return 22;}
    if(live!=baseline)return 23;
    checked(0);
    if(trace!=21 || live!=baseline)return 1;
    for(int n=1;n<8;++n){
        trace=0;
        try {checked(n);return 2;}
        catch(const std::out_of_range&){if(n!=1)return 3;}
        catch(const std::length_error&){if(n!=2&&n!=3)return 4;}
        catch(const std::bad_alloc&){if(n<4)return 5;}
        if(trace!=65 || live!=baseline || fail)return 10+n;
    }
    std::vector<double> v{3.};
    std::string s="ab";
    for(int n=0;n<3;++n){
        trace=0;
        if(local(v,s,n)!=(n?42:3) || trace!=(n?631:21))return 20+n;
    }
}
EOF
for opt in -O0 -O3; do
    "$c" --native-link -fnative-cxx -fgnu-string-abi -fgnu-vector-abi -std=c++23 "$opt" -c api.cpp -o api.o
    "$host" -shared -Wl,-z,text,--fatal-warnings api.o -o libowned.so
    "$host" -std=c++23 "$opt" main.cpp -rdynamic -L. -lowned '-Wl,-rpath,$ORIGIN' -o test
    ./test
done
echo 'native GNU container unwind tests passed'
