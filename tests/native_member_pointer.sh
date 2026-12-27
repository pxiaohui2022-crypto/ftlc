#!/bin/sh
set -eu
c=$(realpath "$1")
host=${CXX:-g++}
export LC_ALL=C
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
cd "$d"
cat >matrix.cpp <<'EOF'
#include <functional>
struct B {int x=20;virtual int a(int n)const{return x+n;}};
struct C {int c=3;virtual int h(int n)const{return c+n;}int k(int n)const{return c*n;}};
struct X:B,C {
    int n=10;
    int a(int v)const override{return n+v;}
    int h(int v)const override{return n-v;}
    int q1(int i)const{return i+1;}
    int q2(int i)const{return i+2;}
    int q3(int i)const{return i+3;}
    int q4(int i)const{return i+4;}
    int q5(int i)const{return i+5;}
    int q6(int i)const{return i+6;}
    int q6(double i)const{return int(i)+10;}
    int& ref(){return n;}
};
using Op=int(X::*)(int)const;
static int run(X* x,Op p,int i){return (x->*p)(i);}
int main(int argc,char**){
    X x;
    Op p[]={&X::q1,&X::q2,&X::q3,&X::q4,&X::q5,&X::q6};
    for(int i=0;i<6;++i)if(run(&x,p[(i+argc)%6],12)!=13+(i+argc)%6)return 1;
    auto b=&B::a;
    if((x.*b)(5)!=15)return 2;
    C* c=&x;
    auto h=&C::h;
    if((c->*h)(2)!=8)return 3;
    if(std::invoke(h,x,4)!=6)return 4;
    Op k=&C::k;
    if(run(&x,k,7)!=21)return 5;
    auto r=&X::ref;
    (x.*r)()=42;
    return x.n!=42;
}
EOF
cat >reflection.cpp <<'EOF'
#include <meta>
struct X {int f()const{return 7;}};
int main(){
    X x;
    auto p=&X::f;
    auto q=&[:^^X::f:];
    return (x.*p)()!=7 || (x.*q)()!=7 || p!=q;
}
EOF
for opt in -O0 -O3; do
    for test in matrix reflection; do
        "$host" -std=c++26 -freflection "$opt" "$test.cpp" -o ref
        ./ref
        "$c" -std=c++26 -freflection --native-link "$opt" "$test.cpp" -o run
        ./run
    done
done
cat >bad.cpp <<'EOF'
struct X {int n=7;virtual int& f(){return n;}};
auto exported=&X::f;
extern "C" int call(){X x;return (x.*exported)();}
EOF
if "$c" --native-link -fnative-cxx -c bad.cpp -o bad.o 2>err; then exit 1; fi
grep -q 'member function pointer cannot have external data linkage' err
echo 'native member pointer tests passed'
