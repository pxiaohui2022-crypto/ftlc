#!/bin/sh
# The deleting destructor occupies the slot after the complete destructor.
# Check the following virtual slot as well as the two destruction paths.
set -eu
export LC_ALL=C
c=$(realpath "$1")
host=${CXX:-g++}
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
cd "$d"
cat >base.h <<'EOF'
extern "C" void note(int) noexcept;
struct Base {
    int x;
    Base(int n):x(n){}
    virtual int first()const {return x;}
    virtual ~Base()=0;
    virtual int last(int n)const=0;
};
struct Child:Base {
    int y;
    Child(int n):Base(n),y(5){}
    ~Child() override;
    int last(int n)const override {return x+y+n;}
};
using F=int(Base::*)(int)const;
Base* make(int);
void dispose(Base*);
F slot();
EOF
cat >impl.inc <<'EOF'
Base::~Base(){note(x);}
Child::~Child(){note(y);}
Base* make(int n){return new Child(n);}
void dispose(Base* p){delete p;}
F slot(){return &Base::last;}
EOF
cat >main.inc <<'EOF'
int n, logbook[6];
extern "C" void note(int value) noexcept {if(n<6)logbook[n]=value;++n;}
int main(){
    Base* p=make(32);
    if(p->first()!=32 || p->last(5)!=42 || (p->*slot())(6)!=43)return 1;
    delete p;
    dispose(new Child(33));
    dispose(nullptr);
    {Child local(34);if(local.last(3)!=42)return 2;}
    if(n!=6)return 3;
    for(int i=0;i<3;++i)if(logbook[2*i]!=5 || logbook[2*i+1]!=32+i)return 4;
}
EOF
{ echo '#include "base.h"'; cat impl.inc; } >lib.cpp
{ echo '#include "base.h"'; cat main.inc; } >user.cpp
{ echo 'export module model;'; echo 'export {'; cat base.h; echo '}'; } >model.cpp
{ echo 'module model;'; cat impl.inc; } >impl.cpp
{ echo 'import model;'; cat main.inc; } >main.cpp
cat >extra.cpp <<'EOF'
struct Unused {virtual ~Unused();virtual int undefined();};
int count;
struct Abstract {virtual ~Abstract()=0;virtual int run()=0;};
Abstract::~Abstract(){++count;}
struct Concrete:Abstract {int run()override{return 2;}};
int main(){
    Abstract* p=new Concrete;
    int value=p->run();
    delete p;
    return value!=2 || count!=1;
}
EOF
for opt in -O0 -O3; do
    "$c" -std=c++23 --native-link -fnative-cxx -fPIC "$opt" -c extra.cpp -o extra.o
    if nm -P -g extra.o | grep -q Unused; then exit 1; fi
    "$host" extra.o -o extra
    ./extra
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
            nm -P -g "$unit.$side.o" | awk '$1~/D[012]Ev$/ && $2=="T"{print $1}' | sort >"$side.names"
        done
        test "$(wc -l <g.names)" -eq 6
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
echo 'native virtual destructor tests passed'
