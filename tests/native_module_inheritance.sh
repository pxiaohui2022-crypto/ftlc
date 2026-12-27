#!/bin/sh
# Constructors and destructors with non-virtual bases share complete
# and base entry points. Verify both aliases and actual subobject offsets.
set -eu
export LC_ALL=C
c=$(realpath "$1")
host=${CXX:-g++}
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
cd "$d"
cat >layers.cpp <<'EOF'
export module layers;
extern "C" void record(int) noexcept;
export namespace test {
struct Left {
    int a;
    Left(int v) noexcept:a(v){record(a);}
    ~Left() noexcept {record(-a);}
};
struct Right {
    int b;
    Right(int v) noexcept:b(v){record(b);}
    ~Right() noexcept {record(-b);}
    operator int()const {return b;}
};
struct Both:Left,Right {
    int c;
    Both(int v) noexcept:Left(v),Right(v+1),c(v+2){record(c);}
    ~Both() noexcept {record(-c);}
    int operator+(int i)const {return a+b+c+i;}
    explicit operator bool()const {return a+b==c;}
    struct Inner {
        int i;
        Inner(int v);
        int get()const {return i;}
        operator int()const {return i;}
    };
};
template<class T> struct Layer:Left,Right {
    T last;
    Layer(T v) noexcept:Left(v),Right(v+1),last(v+2){record(last);}
    ~Layer() noexcept {record(-last);}
    T total()const {return a+b+last;}
};
extern template struct Layer<int>;
}
EOF
cat >methods.cpp <<'EOF'
module layers;
test::Both::Inner::Inner(int v):i(v){}
template struct test::Layer<int>;
EOF
cat >user.cpp <<'EOF'
import layers;
int events[12], n;
extern "C" void record(int v) noexcept {if(n<12)events[n]=v;++n;}
int main(){
    {
        test::Both b(1);
        if(!bool(b) || b+36!=42 || int(static_cast<test::Right&>(b))!=2)return 1;
        test::Both::Inner x(5);
        if(int(x)!=5 || x.get()!=5)return 2;
        test::Layer<int> t(4);
        if(t.total()!=15 || t.b!=5 || t.last!=6)return 3;
    }
    if(n!=12)return 4;
    for(int i=0;i<6;++i)if(events[i]!=i+1 || events[11-i]!=-1-i)return 5;
}
EOF
for opt in -O0 -O3; do
    for unit in layers methods user; do
        "$host" -std=c++23 -fmodules-ts -fPIC "$opt" -c "$unit.cpp" -o "$unit.g.o"
        "$c" -std=c++23 -fmodules -fPIC "$opt" -c "$unit.cpp" -o "$unit.f.o"
    done
    for unit in layers methods; do
        for side in g f; do
            nm -P -g "$unit.$side.o" | awk '$1~/^_ZN/ && $2~/^[TW]$/{print $1,$2}' | sort >"$side.names"
        done
        test -s g.names
        cmp g.names f.names
    done
    for a in g f; do
        for b in g f; do
            for owner in g f; do
                "$host" -Wl,-z,text "layers.$a.o" "methods.$owner.o" "user.$b.o" -o run
                ./run
            done
        done
    done
done
cat >bad.cpp <<'EOF'
export module bad;
export struct A {int n;};
export template<class T> struct V:virtual A {T t;};
template struct V<int>;
EOF
if "$c" -std=c++23 -fmodules -c bad.cpp -o bad.o 2>err; then exit 1; fi
grep -q 'unsupported explicit class instantiation layout' err
echo 'native module non-virtual base tests passed'
