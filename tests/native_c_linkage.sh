#!/bin/sh
# C linkage ignores the surrounding namespace for ELF symbols. Lookups,
# overload resolution and GNU TLS initialization still need the C++ scope.
set -eu
export LC_ALL=C
c=$(realpath "$1")
host=${CXX:-g++}
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
cd "$d"
cat >api.cpp <<'EOF'
export module link.api;
export namespace lib::api {
extern "C" {
extern int shared;
int advance(int);
int (*callback())(int);
extern thread_local int local;
}
}
EOF
cat >impl.cpp <<'EOF'
module link.api;
namespace lib::api {
extern "C" int seed() noexcept;
extern "C" {
int shared=3;
int advance(int value){return value+shared;}
int (*callback())(int){return &advance;}
thread_local int local=seed();
}
}
EOF
cat >client.cpp <<'EOF'
import link.api;
namespace other {
extern "C" int advance(int);
extern "C" int shared;
}
int main(){
    if(lib::api::shared!=3 || &lib::api::shared!=&other::shared) return 1;
    if(lib::api::local!=9 || ++lib::api::local!=10)return 2;
    other::shared=7;
    if (lib::api::callback()!=&other::advance) return 3;
    return lib::api::advance(1)!=8 || lib::api::callback()(5)!=12;
}
EOF
cat >owner.cpp <<'EOF'
namespace source {
extern "C" int offset;
extern "C" int compute(int);
extern "C++" int compute(double x){return int(x)+9;}
}
int offset=4;
int source::compute(int x){return x+offset;}
namespace alias {
extern "C" int compute(int);
extern "C" int foreign(void) noexcept asm("seed");
}
extern "C" int wrapper(int x){return alias::compute(x)+source::compute(2.0)+alias::foreign();}
EOF
cat >user.c <<'EOF'
extern int compute(int), wrapper(int), offset;
int main(void) {
    if(compute(5)!=9 || wrapper(2)!=26)return 1;
    offset=7;
    return compute(5)!=12;
}
EOF
echo 'int seed(void){return 9;}' >seed.c
cc -fPIC -c seed.c -o seed.o
cc -fPIC -c user.c -o user.o
for opt in -O0 -O3; do
    "$host" -std=c++23 -fPIC "$opt" -c owner.cpp -o owner.g.o
    "$c" --native-link -fnative-cxx -std=c++23 -fPIC "$opt" -c owner.cpp -o owner.f.o
    for unit in api impl client; do
        "$host" -std=c++23 -fmodules-ts -fPIC "$opt" -c "$unit.cpp" -o "$unit.g.o"
        "$c" -std=c++23 -fmodules -fPIC "$opt" -c "$unit.cpp" -o "$unit.f.o"
    done
    for a in g f; do
        nm -g "owner.$a.o" | grep -q ' T _ZN6source7computeEd$'
        nm -g "owner.$a.o" | grep -q ' T compute$'
        nm -g "owner.$a.o" | grep -q ' U seed$'
        cc user.o "owner.$a.o" seed.o -o plain
        ./plain
        nm -g "impl.$a.o" | grep -q ' T _ZTHN3lib3api5localE$'
        nm -g "impl.$a.o" | grep -q ' T advance$'
        nm -g "client.$a.o" | grep -q ' U callback$'
        for b in g f; do
            "$host" -shared -Wl,-z,text,-z,defs "api.$a.o" "impl.$b.o" seed.o -o libstep.so
            for u in g f; do
                "$host" "client.$u.o" -L. -lstep '-Wl,-rpath,$ORIGIN' -o run
                ./run
            done
        done
    done
done
reject() {
    printf '%s\nint main(){return 0;}\n' "$1" >bad.cpp
    if "$c" --native-link -fnative-cxx -c bad.cpp -o bad.o 2>err; then exit 1; fi
    grep -Eq 'linkage|redefinition|conflicting types|duplicate export' err
}
reject 'namespace N { int f(int); extern "C" int f(int); }'
reject 'namespace N { extern "C" int f(); extern "C++" int f(); }'
reject 'namespace A {extern "C" int f(int);} namespace B {extern "C" int f(double);}'
reject 'namespace A {extern "C" int f(int);} namespace B {extern "C" int f(int) noexcept;}'
reject 'namespace A {extern "C" int x;} namespace B {extern "C" double x;}'
reject 'namespace A {extern "C" {int x=1;}} namespace B {extern "C" {int x=2;}}'
reject 'int f; namespace A {extern "C" int f();}'
reject 'namespace A {extern "C" int f();} int f;'
reject 'namespace N {extern "C" int x; extern "C++" int x;}'
printf '%s\n' 'module link.api;' 'namespace lib::api {int advance(int n){return n;}}' >bad.cpp
if "$c" -std=c++23 -fmodules -c bad.cpp -o bad.o 2>err; then exit 1; fi
grep -q 'conflicts with a different module' err
echo 'native C language linkage tests passed'
