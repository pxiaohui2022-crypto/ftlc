#!/bin/sh
set -eu
c=$(realpath "$1")
host=${CXX:-g++}
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
cd "$d"
cat >raise.cpp <<'EOF'
#include <cmath>
double root(int n) { if (n<0) throw n; return std::sin(double(n)); }
EOF
cat >start.cpp <<'EOF'
double root(int);
int main(int argc,char**){return !(root(argc)>0.84 && root(argc)<0.85);}
EOF
cat >catch.cpp <<'EOF'
double root(int);
int main() {
    try {root(-42);} catch(int n){return n!=-42;}
    return 1;
}
EOF
for std in c++23 c++26; do
    "$c" --native-link -fnative-cxx "-std=$std" -fno-contracts raise.cpp start.cpp -o plain
    ./plain
    "$c" --native-link -fnative-cxx "-std=$std" -c raise.cpp -o raise.o
    "$c" --native-link -fnative-cxx "-std=$std" -shared -Wl,-z,defs,-z,text raise.o -o libthrow.so
    "$host" -std=c++20 catch.cpp -L. -lthrow '-Wl,-rpath,$ORIGIN' -o caller
    ./caller
done
if "$c" --native-link -fnative-cxx -std=c++101 -shared raise.o -o bad.so 2>err; then exit 1; fi
grep -q 'compile options require a source' err
cat >box.hpp <<'EOF'
#include <vector>
#include <string>
struct Box { std::vector<double> data; std::string text; };
Box update(Box b);
EOF
cat >box.cpp <<'EOF'
#include "box.hpp"
Box update(Box b) {
    b.data.push_back(4.);
    b.text.push_back('!');
    return b;
}
EOF
cat >client.cpp <<'EOF'
#include "box.hpp"
int main() {
    Box a{{1.,3.},"a fairly long string"},b=update(a);
    return a.text.size()!=20 || a.data.size()!=2 || b.data.size()!=3 || b.data[2]!=4.
        || b.text.size()!=21 || b.text[20]!='!' || a.text.data()==b.text.data();
}
EOF
for name in client box; do
    "$c" --native-link -fnative-cxx -fgnu-string-abi -fgnu-vector-abi -std=c++23 -O3 -c "$name.cpp" -o "$name.o"
    "$host" -std=c++23 -O3 -c "$name.cpp" -o "$name.g.o"
done
for pair in 'client.o box.g.o' 'client.g.o box.o' 'client.o box.o'; do
    "$c" --native-link -fnative-cxx -fgnu-string-abi -fgnu-vector-abi $pair -o mixed
    ./mixed
done
echo 'native C++ runtime link tests passed'
