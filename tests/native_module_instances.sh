#!/bin/sh
# Explicit instantiations live in the implementation unit. The partition,
# its importer and the user must not contribute duplicate initializers.
set -eu
export LC_ALL=C
c=$(realpath "$1")
host=${CXX:-g++}
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
cd "$d"
cat >part.cpp <<'EOF'
export module store:part;
extern "C" int note(int) noexcept;
export struct Item {
    int value;
    Item(int i) noexcept : value(note(i)) {}
    ~Item() noexcept {note(-value);}
};
export template<class T> T add(T);
export template<class T> T sum(T a,T b){return a+b;}
export template<class T> T sum(T a){return a+3;}
export template<class T> struct Box {
    T n;
    Box(T i):n(i+1){}
    ~Box(){note(7);}
    T read()const {return n;}
    T late(T i)const;
    T operator+()const {return n;}
    T operator+(T i)const {return i+n;}
    T operator()(T i)const {return i-n;}
    T operator[](T i)const {return n-i;}
    explicit operator bool()const {return n!=0;}
    inline static Item item{1};
    inline static thread_local Item local{3};
};
export template<class T> inline int value=note(2);
export template<class T> inline thread_local int current=note(4);
extern template int add<int>(int);
extern template int sum(int);
extern template struct Box<int>;
extern template int value<int>;
extern template int current<int>;
EOF
cat >store.cpp <<'EOF'
export module store;
export import :part;
EOF
cat >impl.cpp <<'EOF'
module store;
template<class T> T add(T i){return i+2;}
template<class T> T Box<T>::late(T i)const {return i+n;}
template int add<int>(int);
template int sum<int>(int);
template struct Box<int>;
template int value<int>;
template int current<int>;
EOF
cat >user.cpp <<'EOF'
import store;
extern "C" int check(){
    Box<int> box(5);
    return box.read()!=6 || box.late(3)!=9 || add(6)!=8 || sum(10)!=13 ||
           +box!=6 || box+3!=9 || box(7)!=1 || box[1]!=5 || !bool(box) ||
           Box<int>::item.value!=1 || value<int>!=2 ||
           Box<int>::local.value!=3 || current<int>!=4;
}
EOF
cat >driver.cpp <<'EOF'
#include <cassert>
#include <cstdio>
#include <pthread.h>
extern "C" int check();
extern "C" int note(int n) noexcept {
    std::printf("%d\n",n);
    return n;
}
void* worker(void*){
    assert(!check() && !check());
    return nullptr;
}
int main(){
    pthread_t thread;
    assert(!pthread_create(&thread,nullptr,worker,nullptr));
    assert(!pthread_join(thread,nullptr));
}
EOF
"$host" -pthread -c driver.cpp -o driver.o
printf '%s\n' -1 -3 1 2 3 4 7 7 | sort >expected
for opt in -O0 -O3; do
    for f in part store impl user; do
        "$host" -std=c++23 -fmodules-ts -fPIC "$opt" -c "$f.cpp" -o "$f.g.o"
        "$c" -std=c++23 -fmodules -fPIC "$opt" -c "$f.cpp" -o "$f.f.o"
    done
    for side in g f; do
        nm -P -g "impl.$side.o" | awk '$1~/^_Z/ && $2~/^[uW]$/ && $1!~/^_ZTW/{print $1,$2}' | sort >"$side.names"
    done
    cmp g.names f.names
    test "$(wc -l <f.names)" -eq 23
    for obj in part store user; do
        nm -P -g "$obj.f.o" | awk '$1~/^_Z/ && $2~/^[uW]$/ {exit 1}'
    done
    for a in g f; do
        for b in g f; do
            "$host" -pthread -Wl,-z,text driver.o "impl.$a.o" "user.$b.o" "store.$b.o" "part.$a.o" -o run
            ./run >actual
            sort actual >sorted
            cmp expected sorted
        done
    done
done
bad(){
    printf '%s\n' 'export module bad;' "$1" >bad.cpp
    if "$c" -std=c++23 -fmodules -c bad.cpp -o bad.o 2>error; then
        echo "incorrectly accepted $1" >&2
        exit 1
    fi
    grep -q 'explicit instantiation' error || { cat error >&2; exit 1; }
}
bad 'export template<class T> T f(T i){return i;} template int f<int>(double);'
bad 'export template<class T> T f(T i){return i;} template double f<int>(int);'
bad 'export template<class T> int v=0; template double v<int>;'
bad 'export template<class T> T f(T i){return i;} template int f<int>(int); template int f<int>(int);'
bad 'export template<class T> T f(T i); template int f<int>(int);'
bad 'export template<class T> struct X; template struct X<int>;'
bad 'export template<class T> struct X{}; template struct X<int>; template struct X<int>;'
bad 'export template<class T> struct X{int f(T i)const{return i;}}; template int X<int>::f(int);'
bad 'export template<class T> struct X{static int n;}; extern template int X<int>::n; template int X<int>::n;'
bad 'export template<class T> extern int x; template int x<int>;'
echo 'native explicit module instantiation tests passed'
