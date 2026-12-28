#!/bin/sh
set -eu
export LC_ALL=C
c=$(realpath "$1")
host=${CXX:-g++}
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
cd "$d"
cat >factory.cpp <<'EOF'
export module factory;
export auto increment(){return [](int i){return i+1;};}
export auto add(int n){return [n](int i){return i+n;};}
export auto scale(double r){return [r](double i){return i*r;};}
EOF
cat >relay.cpp <<'EOF'
export module relay;
import factory;
export auto get_add(int i){return add(i);}
export auto get_scale(double r){return scale(r);}
export auto get_increment(){return increment();}
EOF
cat >user.cpp <<'EOF'
import relay;
int main(){
    auto local=[](int n){return n+1;};
    auto a=get_add(32);
    auto b=get_scale(2.25);
    auto c=get_increment();
    return a(local(9))!=42 || b(4)!=9 || c(41)!=42;
}
EOF
for opt in -O0 -O3; do
    for unit in factory relay user; do
        "$host" -std=c++23 -fmodules-ts -fPIC "$opt" -c "$unit.cpp" -o "$unit.g.o"
        "$c" -std=c++23 -fmodules -fPIC "$opt" -c "$unit.cpp" -o "$unit.f.o"
    done
    for a in g f; do
        for b in g f; do
            for u in g f; do
                "$host" -Wl,-z,text "factory.$a.o" "relay.$b.o" "user.$u.o" -o run
                ./run
            done
        done
    done
done
cat >bad.cpp <<'EOF'
export module bad;
export auto multi(int a,int b){return [a,b](int i){return a+b+i;};}
EOF
if "$c" -std=c++23 -fmodules -c bad.cpp -o bad.o 2>err; then exit 1; fi
grep -q 'unsupported exported C++ definition' err
echo 'native module closure return tests passed'
