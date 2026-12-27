#!/bin/sh
# A virtual call through the second base must adjust this before invoking
# an override. The vtable owner, method provider and caller are independent.
set -eu
export LC_ALL=C
c=$(realpath "$1")
host=${CXX:-g++}
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
cd "$d"
cat >types.h <<'EOF'
extern "C" void note(int) noexcept;
struct Left {
    int x;
    Left(int n):x(n){}
    virtual int a(int i)const {return x+i;}
    virtual ~Left();
};
struct Right {
    int y;
    Right(int n):y(n){}
    virtual ~Right();
    virtual int b(int i)const=0;
    virtual int c(int i)const {return y-i;}
};
struct Both:Left,Right {
    int z;
    Both(int n):Left(n),Right(n+1),z(n+2){}
    ~Both() override;
    int b(int i)const override;
    int a(int i)const override;
};
using F=int(Both::*)(int)const;
F slot();
Right* make(int);
int invoke(Right*,int);
void release(Right*);
EOF
cat >impl.inc <<'EOF'
Left::~Left(){note(x);}
Right::~Right(){note(y);}
Both::~Both(){note(z);}
int Both::b(int i)const{return y+z+i;}
int Both::a(int i)const{return x+z+i;}
F slot(){return &Right::b;}
Right* make(int n){return new Both(n);}
int invoke(Right* p,int n){return p->b(n)+p->c(n);}
void release(Right* p){delete p;}
EOF
cat >main.inc <<'EOF'
int n, logbook[6];
extern "C" void note(int v) noexcept {if(n<6)logbook[n]=v;++n;}
int main(){
    static_assert(sizeof(Both)==32);
    Right* r=make(17);
    Both* obj=dynamic_cast<Both*>(r);
    Left* l=dynamic_cast<Left*>(r);
    if(!l || !obj || l!=static_cast<Left*>(obj))return 1;
    if(dynamic_cast<Right*>(l)!=r || dynamic_cast<void*>(r)!=obj)return 2;
    if(typeid(*r)!=typeid(Both) || typeid(*r)==typeid(Right))return 3;
    if(l->a(5)!=41 || r->b(5)!=42 || r->c(5)!=13 || invoke(r,6)!=55)return 4;
    if((obj->*slot())(5)!=42 || (r->*&Right::b)(6)!=43)return 5;
    delete r;
    if(n!=3 || logbook[0]!=19 || logbook[1]!=18 || logbook[2]!=17)return 6;
    release(new Both(32));
    if(n!=6 || logbook[3]!=34 || logbook[4]!=33 || logbook[5]!=32)return 7;
}
EOF
{ echo '#include "types.h"'; cat impl.inc; } >lib.cpp
{ echo '#include <typeinfo>'; echo '#include "types.h"'; cat main.inc; } >user.cpp
{ echo 'export module model;'; echo 'export {'; cat types.h; echo '}'; } >model.cpp
{ echo 'module model;'; cat impl.inc; } >impl.cpp
{ echo '#include <typeinfo>'; echo 'import model;'; cat main.inc; } >main.cpp
cat >three.cpp <<'EOF'
struct A { virtual A* self(){return this;} };
struct B { virtual int f(){return -1;} };
struct C { virtual int f(){return -2;} };
struct D:A,B,C {
    int x;
    D(int n):x(n){}
    D* self() override {return this;}
    int f() override {return x;}
};
int test(B* p,C* q){return p->f()+q->f();}
int main(){
    D d(21);
    A* a=&d;
    C* c=&d;
    return test(&d,c)!=42 || a->self()!=a || dynamic_cast<B*>(c)!=static_cast<B*>(&d);
}
EOF
for opt in -O0 -O3; do
    "$host" -std=c++23 "$opt" three.cpp -o ref
    ./ref
    "$c" -std=c++23 --native-link -fnative-cxx -fPIC "$opt" -c three.cpp -o three.o
    "$host" three.o -o three
    ./three
    for unit in lib user; do
        "$host" -std=c++23 -fPIC "$opt" -c "$unit.cpp" -o "$unit.g.o"
        "$c" -std=c++23 --native-link -fnative-cxx -fPIC "$opt" -c "$unit.cpp" -o "$unit.f.o"
    done
    for unit in model impl main; do
        "$host" -std=c++23 -fmodules-ts -fPIC "$opt" -c "$unit.cpp" -o "$unit.g.o"
        "$c" -std=c++23 -fmodules -fPIC "$opt" -c "$unit.cpp" -o "$unit.f.o"
    done
    for unit in lib impl; do
        for side in g f; do
            nm -P -g "$unit.$side.o" | awk '$1~/^_ZTh/ && $2=="T"{print $1}' | sort >"$side.names"
        done
        test "$(wc -l <g.names)" -eq 3
        cmp g.names f.names
    done
    for a in g f; do
        for b in g f; do
            "$host" -Wl,-z,text "lib.$a.o" "user.$b.o" -o run
            ./run
            for owner in g f; do
                "$host" -Wl,-z,text "model.$owner.o" "impl.$a.o" "main.$b.o" -o run
                ./run
            done
        done
    done
done
cat >repeat.cpp <<'EOF'
struct P {virtual void f(){}};
struct A:P {};
struct B:P {};
struct D:A,B {};
EOF
cat >covariant.cpp <<'EOF'
struct A {virtual void f(){}};
struct B {virtual B* self(){return this;}};
struct D:A,B {D* self()override{return this;}};
EOF
for unit in repeat covariant; do
    "$host" -std=c++23 -c "$unit.cpp" -o ref.o
    if "$c" -std=c++23 --native-link -fnative-cxx -c "$unit.cpp" -o bad.o 2>err; then exit 1; fi
    case "$unit" in
        repeat) grep -q 'unsupported derived virtual class layout' err ;;
        covariant) grep -q 'unsupported covariant virtual return adjustment' err ;;
    esac
done
echo 'native multiple inheritance virtual tests passed'
