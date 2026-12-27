#!/bin/sh
# A class template owns its table at the instantiation site, unlike a
# non-template class attached to the interface of the same module.
set -eu
export LC_ALL=C
c=$(realpath "$1")
host=${CXX:-g++}
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
cd "$d"
cat >model.cpp <<'EOF'
export module model;
extern "C" void note(int) noexcept;
export template<class T> struct Base {
    T x;
    Base(T n):x(n){}
    virtual int f(int n)const {return x+n;}
    virtual ~Base(){note(x);}
};
export template<class T> struct Second {
    Second(){}
    virtual ~Second(){}
    virtual int b()const {return -1;}
};
export template<class T> struct Derived:Base<T>,Second<T> {
    int b()const override {return this->x+y;}
    T y;
    Derived(T n):Base<T>(n),y(5){}
    int f(int n)const override {return this->x+y+n;}
    ~Derived() override=default;
};
extern template struct Second<int>;
extern template struct Base<int>;
extern template struct Derived<int>;
EOF
cat >impl.cpp <<'EOF'
module model;
template struct Base<int>;
template struct Derived<int>;
template struct Second<int>;
EOF
cat >user.cpp <<'EOF'
#include <typeinfo>
import model;
int n,last;
extern "C" void note(int v) noexcept {last=v;++n;}
int call(Base<int>* b){return b->f(5);}
int main(){
    Base<int>* r=new Derived<int>(32);
    if(call(r)!=42 || dynamic_cast<Derived<int>*>(r)==nullptr)return 1;
    if(typeid(*r)!=typeid(Derived<int>))return 2;
    auto p=dynamic_cast<Second<int>*>(r);
    if(!p || p->b()!=37)return 3;
    delete p;
    return n!=1 || last!=32;
}
EOF
for mode in explicit implicit; do
    if [ "$mode" = implicit ]; then
        sed '/extern template/d' model.cpp >implicit.cpp
        mv implicit.cpp model.cpp
        echo 'module model;' >impl.cpp
    fi
    for opt in -O0 -O3; do
        for unit in model impl user; do
            "$host" -std=c++23 -fmodules-ts -fPIC "$opt" -c "$unit.cpp" -o "$unit.g.o"
            "$c" -std=c++23 -fmodules -fPIC "$opt" -c "$unit.cpp" -o "$unit.f.o"
        done
        if [ "$mode" = explicit ]; then
            for side in g f; do
                nm -P -g --defined-only "impl.$side.o" | awk '/W5model/{print $1,$2}' | sort >"$side.names"
                if nm -P -g --defined-only "model.$side.o" "user.$side.o" | grep -Eq '^_Z[NT].*W5model'; then
                    echo "consumer or module interface redefined an explicit instantiation" >&2
                    exit 1
                fi
            done
            grep -q '^_ZTVW5model7DerivedIiE V' g.names
            grep -q '^_ZThn16_NW5model7DerivedIiED0Ev W' g.names
            cmp g.names f.names
        fi
        for a in g f; do
            for b in g f; do
                for u in g f; do
                    "$host" -Wl,-z,text "model.$a.o" "impl.$b.o" "user.$u.o" -o run
                    ./run
                done
            done
        done
    done
done
cat >lazy.cpp <<'EOF'
export module lazy;
export template<class T> struct Node {
    virtual int get(){static_assert(sizeof(T)>1000);return 1;}
};
static_assert(sizeof(Node<int>)>0);
EOF
"$host" -std=c++23 -fmodules-ts -c lazy.cpp -o ref.o
"$c" -std=c++23 -fmodules -c lazy.cpp -o lazy.o
if nm -P -g lazy.o | grep -q '4NodeIiE'; then exit 1; fi
echo 'Node<int> n;' >>lazy.cpp
if "$host" -std=c++23 -fmodules-ts -c lazy.cpp -o ref.o 2>ref.err; then exit 1; fi
if "$c" -std=c++23 -fmodules -c lazy.cpp -o bad.o 2>err; then exit 1; fi
grep -q 'static assertion failed' err
echo 'native module virtual instantiation tests passed'
