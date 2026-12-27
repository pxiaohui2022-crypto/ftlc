#!/bin/sh
# Keep the full Itanium member pointer in constant evaluation, including
# when a computed constant is subsequently used by native code.
set -eu
export LC_ALL=C
c=$(realpath "$1")
host=${CXX:-g++}
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
cd "$d"
cat >literal.cpp <<'EOF'
struct X { constexpr int f() const { return 7; } };
constexpr auto p=&X::f;
static_assert(p!=nullptr);
static_assert((X{}.*p)()==7);
int main(){return (X{}.*p)()!=7;}
EOF
cat >table.cpp <<'EOF'
struct X {
    int x;
    constexpr int f(int i) const {return x+i;}
    constexpr int g(int i) const {return x*i;}
};
using P=int(X::*)(int)const;
constexpr P table[]={&X::f,&X::g,nullptr};
constexpr P get(int i){P result=table[i];return result;}
constexpr auto p=get(0);
constexpr auto q=get(2);
constexpr int run(P f){return (X{7}.*f)(3);}
constexpr bool clear(){P f=&X::f;f=nullptr;return !f && f==get(2);}
static_assert(p==&X::f && p!=&X::g);
static_assert(q==nullptr);
static_assert(run(table[0])==10 && run(get(1))==21);
static_assert(clear());
int main(){
    constexpr auto local=get(1);
    static_assert(run(local)==21);
    return run(p)!=10 || run(local)!=21 || q!=nullptr;
}
EOF
cat >adjust.cpp <<'EOF'
struct A {int a;};
struct B {
    int b;
    constexpr int f(int i) const {return b+i;}
    constexpr int g(int i) const {return b*i;}
};
struct D:A,B {int c;};
using P=int(D::*)(int)const;
constexpr P f=&B::f;
constexpr P g=&B::g;
constexpr P choose(int n){if(n)return f;return g;}
constexpr int run(P p){D obj{{2},{7},4};return (obj.*p)(3);}
static_assert(f!=g && choose(0)==g && choose(1)==&B::f);
static_assert(run(g)==21 && run(choose(1))==10);
int main(){return run(g)!=21 || run(choose(1))!=10;}
EOF
cat >owner.cpp <<'EOF'
export module Member;
struct S {};
static constexpr void (S::*mfn)()=nullptr;
constexpr auto copy(){auto result=mfn;return result;}
static const int& ref=456;
constexpr int read_ref(){return ref;}
EOF
cat >client.cpp <<'EOF'
module Member;
static_assert(copy()==nullptr);
static_assert(read_ref()==456);
EOF
for opt in -O0 -O3; do
    for unit in literal table adjust; do
        "$host" -std=c++23 "$opt" "$unit.cpp" -o ref
        ./ref
        "$c" --native-link -fnative-cxx -std=c++23 -Werror=static-assert-unchecked "$opt" -c "$unit.cpp" -o test.o
        "$host" test.o -o run
        ./run
    done
    for unit in owner client; do
        "$host" -std=c++23 -fmodules-ts "$opt" -c "$unit.cpp" -o ref.o
        "$c" -std=c++23 -fmodules -Werror=static-assert-unchecked "$opt" -c "$unit.cpp" -o test.o
    done
done
sed 's/==7/==8/' literal.cpp >wrong.cpp
sed 's/constexpr int f/int f/' literal.cpp >ordinary.cpp
echo 'int n=456; static const int& ref=n; static_assert(ref==456);' >mutable.cpp
for unit in wrong ordinary mutable; do
    if "$host" -std=c++23 -c "$unit.cpp" -o ref.o >ref.log 2>&1; then exit 1; fi
    if "$c" --native-link -fnative-cxx -std=c++23 -Werror=static-assert-unchecked -c "$unit.cpp" -o test.o >err 2>&1; then exit 1; fi
    case "$unit" in
        wrong) grep -q 'error: static assertion failed' err ;;
        *) grep -q 'error: non-constant condition for static assertion' err ;;
    esac
done
