#!/bin/sh
set -eu
c=$(realpath "$1")
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
host=${CXX:-g++}
cd "$d"
cat >box.hpp <<'EOF'
#include <string>
#include <vector>
namespace interop {
using Data = std::vector<double>;
using Text = std::string;
struct Box {
    long count;
    Data data;
    Text label;
    Box(long,Data,Text);
    Data append(Data,double) const;
    Text title() const;
    Text decorate(Text) const;
    static Box create(long);
};
}
EOF
cat >library.cpp <<'EOF'
#include "box.hpp"
namespace interop {
Box::Box(long n,Data d,Text s) : count(n), data(static_cast<Data&&>(d)), label(static_cast<Text&&>(s)) {}
Data Box::append(Data d, double x) const {
    d.push_back(data[0]+x); return d;
}
Text Box::title() const {return label;}
Text Box::decorate(Text s) const {s+=label;return s;}
Box Box::create(long n){return Box(n, Data{7.,8.}, "picked");}
}
EOF
cat >check.cpp <<'EOF'
#include "box.hpp"
int main(){
    using namespace interop;
    Data d{5.,9.};
    Text s(48,'x');
    Box b(4,d,s);
    if(b.count!=4 || b.data.size()!=2 || b.data[1]!=9. || b.data.data()==d.data())return 1;
    if(s.size()!=48 || b.label.size()!=48 || b.label.data()==s.data())return 2;
    Data more=b.append(d,8.);
    if(more.size()!=3 || more[2]!=13. || d.size()!=2)return 3;
    Text t=b.title();
    if(t.size()!=48 || t[47]!='x' || t.data()==b.label.data())return 4;
    Text u=b.decorate("abc");
    if(u.size()!=51 || u[2]!='c' || u[50]!='x')return 5;
    Box a=Box::create(7);
    if(a.count!=7 || a.data[1]!=8. || a.label.size()!=6 || a.label[5]!='d')return 6;
}
EOF
for opt in -O0 -O3; do
    for name in library check; do
        "$host" -std=c++23 -fPIC "$opt" -c "$name.cpp" -o "$name.g.o"
        "$c" --native-link -fnative-cxx -fgnu-vector-abi -fgnu-string-abi -std=c++23 "$opt" -c "$name.cpp" -o "$name.f.o"
    done
    for p in f g; do
        "$host" -shared -Wl,-z,defs,-z,text "library.$p.o" -o libbox.so
        for t in g f; do
            "$host" "check.$t.o" -L. -lbox '-Wl,-rpath,$ORIGIN' -o run
            ./run
        done
    done
done
echo 'native owned method tests passed'
