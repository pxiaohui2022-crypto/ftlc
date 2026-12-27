#!/bin/sh
set -eu
c=$(realpath "$1")
host=${CXX:-g++}
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
cd "$d"
cat >deduce.cpp <<'EOF'
#include <vector>
template<class T> int pick(const std::vector<T>& x){return int(x[0]);}
template<class T,class A> int other(std::vector<T,A>& x){return int(x.back());}
struct Box {template<class T> int first(const std::vector<T>& x){return int(x[0]);}};
int main(){std::vector<double> x{3,4};Box b; return pick(x)!=3 || other(x)!=4 || b.first(x)!=3;}
EOF
cat >tpl.cpp <<'EOF'
#include <vector>
#include <string>
template<class C,class T,class A> int bits(const std::basic_string<C,T,A>& s){return s.size();}
template<template<class...> class C, class T, class A> int which(const C<T,A>& t){return t.size();}
int main(){std::vector<int> x{1,3}; return bits(std::string("xyz"))!=3||which(x)!=2;}
EOF
for unit in deduce tpl; do
    "$host" -std=c++23 -O3 "$unit.cpp" -o ref
    ./ref
    for opt in -O0 -O3; do
        "$c" --native-link -fnative-cxx -fgnu-vector-abi -fgnu-string-abi -std=c++23 "$opt" "$unit.cpp" -o run
        ./run
    done
done
echo 'native GNU template deduction passed'
