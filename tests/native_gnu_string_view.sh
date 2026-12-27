#!/bin/sh
# A string constructed from a view must own exactly the specified bytes.
set -eu
c=$(realpath "$1")
host=${CXX:-g++}
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
cd "$d"
cat >api.cpp <<'EOF'
#include <string>
#include <string_view>
using V=std::string_view;
using S=std::string;
unsigned long c_length(const char* p) { return V(p).size(); }
S from_view(const char* p, unsigned long n) { V v(p,n); return S(v); }
S empty_view() {return S(V{});}
S temp_view(const char* p, unsigned long n) {return S(V(p,n));}
S update(const char* p, unsigned long n) {
    V v(p,n);
    S out;
    out=v;
    out+=v;
    out.append(v);
    return out;
}
S borrowed(S s) {
    V v(s.data()+1,s.size()-1);
    s.assign(v);
    V rest(s.data(),s.size());
    s+=rest;
    return s;
}
EOF
cat >host.cpp <<'EOF'
#include <cassert>
#include <string>
using S=std::string;
unsigned long c_length(const char*);
S empty_view();
S from_view(const char*,unsigned long);
S temp_view(const char*,unsigned long);
S update(const char*,unsigned long);
S borrowed(S);
int main() {
    assert(empty_view().empty());
    for (unsigned n: {0,1,14,15,16,17,31,4096}) {
        S a(n,'q');
        if (n>2) a[2]=0;
        assert(c_length(a.c_str())==(n>2 ? 2 : n));
        S b=from_view(a.data(),n);
        assert(b==a && b.data()!=a.data());
        assert(temp_view(a.data(),n)==a);
        assert(update(a.data(),n)==a+a+a);
        if (n) assert(borrowed(a)==a.substr(1)+a.substr(1));
    }
}
EOF
"$host" -std=c++23 -O2 -c host.cpp -o host.o
"$host" -std=c++23 -O2 -c api.cpp -o g.o
"$host" host.o g.o -o check
./check
for opt in -O0 -O3; do
    "$c" --native-link -fnative-cxx -fgnu-string-abi -std=c++23 "$opt" -c api.cpp -o f.o
    "$host" host.o f.o -o run
    ./run
done
echo 'GNU string view tests passed'
