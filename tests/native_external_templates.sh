#!/bin/sh
set -eu
export LC_ALL=C
c=$(realpath "$1")
host=${CXX:-g++}
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
cd "$d"
build() { "$c" --native-link -fnative-cxx -std=c++23 "$@"; }
cat >api.h <<'EOF'
namespace lib {
struct Item {int n;};
template<class T> T add(T,T);
template<class T,int N> T shift(const T&);
template<class T> T echo(T);
template<class T> T change(T);
template<class T> T& ref(){static T holder=10;return holder;}
}
EOF
cat >lib.cpp <<'EOF'
#include "api.h"
namespace lib {
template<class T> T add(T a,T b){return a+b;}
template<class T,int N> T shift(const T& x){return x+N;}
template<class T> T echo(T x){return x;}
template<> int change<int>(int x){return x+1;}
template int add<int>(int,int);
template int shift<int,-2>(const int&);
template Item echo(Item);
template int& ref<int>();
}
EOF
cat >user.cpp <<'EOF'
#include "api.h"
namespace lib {
extern template int shift<int,-2>(const int&);
extern template int& ref<int>();
template<> int change<int>(int);
}
int (*sum)(int,int)=&lib::add<int>;
int main(){
    if(sum(10,32)!=42 || lib::shift<int,-2>(44)!=42)return 1;
    if(lib::echo(lib::Item{42}).n!=42 || lib::change(41)!=42)return 2;
    if(lib::ref<int>()!=10)return 3;
    lib::ref<int>()=42;
    return lib::ref<int>()!=42;
}
EOF
for opt in -O0 -O3; do
    for unit in lib user; do
        "$host" -std=c++23 -fPIC "$opt" -c "$unit.cpp" -o "$unit.g.o"
        build -fPIC "$opt" -c "$unit.cpp" -o "$unit.f.o"
    done
    for side in g f; do
        nm -P -g "lib.$side.o" | awk '/^_Z/ {print $1, $2}' | sort >"$side.names"
    done
    cmp g.names f.names
    nm -P -g user.f.o | grep -q '^_ZN3lib3addIiEET_S1_S1_ U'
    if nm -P -g user.f.o | grep -q 'holder'; then exit 1; fi
    for lib in g f; do
        for user in g f; do
            "$host" -Wl,-z,text "lib.$lib.o" "user.$user.o" -o run
            ./run
        done
    done
done
reject() {
    printf '%s\n' "$1" >bad.cpp
    if build -c bad.cpp -o bad.o >err 2>&1; then echo "accepted $1"; exit 1; fi
    grep -q "$2" err || { cat err; exit 1; }
}
reject 'template<class T> T f(T);template int f(int);' 'requires a definition'
reject 'template<class T> T f(T n){return n;}template int f(double);' 'does not match'
reject 'template<class T> static T f(T);int g(){return f(1);}' 'unsupported C ABI'
reject 'template<class T> int f(T);namespace {struct X{};}int g(){return f(X{});}' 'unsupported C ABI'
echo 'native external function template tests passed'
