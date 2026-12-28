#!/bin/sh
# Imported non-inline functions with deduced return types need their
# definitions for deduction, while the defining TU alone emits the symbol.
set -eu
export LC_ALL=C
c=$(realpath "$1")
host=${CXX:-g++}
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
cd "$d"
cat >api.h <<'EOF'
template<class T> struct Value {T data;};
template<class T> struct Tag {};
template<int N> struct Many {int data[N];};
int inspect(const Value<int>*);
Value<double> echo(Value<double>);
int add(Tag<int>,int,int);
int sum(Many<3>);
EOF
cat >defs.inc <<'EOF'
int inspect(const Value<int>* p){return p->data;}
Value<double> echo(Value<double> v){return v;}
int add(Tag<int>,int x,int y){return x+y;}
int sum(Many<3> p){return p.data[0]+p.data[1]+p.data[2];}
EOF
cat >checks.inc <<'EOF'
int checks(){
    Value<int> p{42};
    if(inspect(&p)!=42 || echo({3.25}).data!=3.25)return 1;
    if(add({},11,31)!=42 || sum({{10,12,20}})!=42)return 2;
    return 0;
}
EOF
{ echo '#include "api.h"'; cat defs.inc; } >lib.cpp
{ echo '#include "api.h"'; cat checks.inc; echo 'int main(){return checks();}'; } >plain.cpp
{ echo 'export module records;'; echo 'export {'; cat api.h; echo '}'; cat defs.inc; } >records.cpp
cat >>records.cpp <<'EOF'
export auto make(int n){
    struct Item {int x;};
    return Item{n};
}
export decltype(auto) ref(int& n){return (n);}
export auto trailing(int n)->int{return n+1;}
EOF
{ echo 'import records;'; cat checks.inc; } >user.cpp
cat >>user.cpp <<'EOF'
int main(){
    auto object=make(17);
    if(object.x!=17 || trailing(41)!=42)return 3;
    ref(object.x)=42;
    if(object.x!=42)return 4;
    return checks();
}
EOF
for opt in -O0 -O3; do
    for unit in lib plain; do
        "$host" -std=c++23 -fPIC "$opt" -c "$unit.cpp" -o "$unit.g.o"
        "$c" -std=c++23 --native-link -fnative-cxx -fPIC "$opt" -c "$unit.cpp" -o "$unit.f.o"
    done
    for unit in records user; do
        "$host" -std=c++23 -fmodules-ts -fPIC "$opt" -c "$unit.cpp" -o "$unit.g.o"
        "$c" -std=c++23 -fmodules -fPIC "$opt" -c "$unit.cpp" -o "$unit.f.o"
    done
    for unit in lib records; do
        for side in g f; do
            nm -P -g --defined-only "$unit.$side.o" | awk '$2=="T"{print $1}' | sort >"$side.names"
        done
        cmp g.names f.names
    done
    nm -P -g user.f.o | grep -q '^_ZW7records4makei U'
    for a in g f; do
        for b in g f; do
            "$host" -Wl,-z,text "lib.$a.o" "plain.$b.o" -o run
            ./run
            "$host" -Wl,-z,text "records.$a.o" "user.$b.o" -o run
            ./run
        done
    done
done
cat >duplicate.cpp <<'EOF'
module records;
auto make(int n){return n;}
EOF
if "$c" -std=c++23 -fmodules -c duplicate.cpp -o bad.o 2>err; then exit 1; fi
grep -Eq 'redefinition|conflict' err
cat >unsupported.cpp <<'EOF'
template<class T> struct Owner {T data;~Owner(){}};
int f(Owner<int> v){return v.data;}
EOF
if "$c" -std=c++23 --native-link -fnative-cxx -c unsupported.cpp -o bad.o 2>err; then exit 1; fi
grep -q 'unsupported exported C++ definition' err
echo 'native record boundary tests passed'
