#!/bin/sh
set -eu
export LC_ALL=C
c=$(realpath "$1")
host=${CXX:-g++}
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
cd "$d"
build() { "$c" -std=c++23 -fmodules "$@"; }
cat > note.cpp <<'EOC'
#include <cstdio>
extern "C" int note(int i){std::printf("%d\n", i);return i;}
EOC
cat > inst.cpp <<'EOC'
export module inst;
extern "C" int note(int);
export namespace lib {
struct Track {
    int value;
    Track(int n) : value(n) {note(n);}
    ~Track() {note(-value);}
};
template<class T> constexpr int constant=8;
template<class T> int counter=7;
template<class T> inline int choice=1;
template<class T> inline int choice<T*> = note(2);
template<unsigned long N> inline Track item{N};
template<class T, int N> struct A {
    inline static Track tracked{N};
    inline static int unused=note(99);
    static int outside;
};
template<class T,int N> int A<T,N>::outside=note(N+1);
inline int *first=&A<int,3>::tracked.value;
struct B { template<class T> inline static int value=note(5); };
inline int& local(){static int value=note(6);return value;}
const int* caddr(){return &constant<int>;}
int* addr(int i) {
    if(i==0) return &counter<Track>;
    if(i==1) return &item<1>.value;
    if(i==2) return &choice<int*>;
    if(i==3) return &A<int,3>::tracked.value;
    if(i==4) return &A<int,3>::outside;
    if(i==5) return &B::value<int>;
    return &local();
}
}
EOC
cat > use.cpp <<'EOC'
import inst;
extern "C" int note(int);
static_assert(lib::constant<int> == 8);
int main() {
    note(10);
    if(lib::caddr()!=&lib::constant<int>) return 1;
    if(lib::first!=&lib::A<int,3>::tracked.value) return 4;
    int *p[]={&lib::counter<lib::Track>, &lib::item<1>.value,
              &lib::choice<int*>, &lib::A<int,3>::tracked.value,
              &lib::A<int,3>::outside, &lib::B::value<int>, &lib::local()};
    for(int i=0;i!=7;++i){
        if(lib::addr(i)!=p[i] || *p[i]!=(i?i:7)) return 2;
        ++*p[i];
        if(*lib::addr(i)!=(i?i:7)+1) return 3;
    }
    // No reference in the interface to this specialization.
    return lib::item<9>.value!=9;
}
EOC
"$host" -c note.cpp -o note.o
for opt in -O0 -O3; do
    for f in inst use; do
        "$host" -std=c++23 -fmodules-ts -fPIC "$opt" -c "$f.cpp" -o "$f.g.o"
        build -fPIC "$opt" -c "$f.cpp" -o "$f.f.o"
    done
    for side in f g; do
        nm -g "use.$side.o" | grep -q ' u _ZGVN3libW4inst4itemILm9EEE$'
        nm -g "inst.$side.o" | grep -q ' u _ZN3libW4inst1AIiLi3EE7outsideE$'
        if nm -g "inst.$side.o" | grep -q '6unusedE$'; then exit 1; fi
        for user in f g; do
            for order in "inst.$side.o use.$user.o" "use.$user.o inst.$side.o"; do
                "$host" $order note.o -o run
                ./run > trace
                # Template initializations are unordered. Each construction
                # happens once, with teardown in reverse construction order.
                awk '
                  $1==10 {main=NR}
                  $1==1 || $1==3 {stack[++n]=-($1+1)}
                  $1==9 {stack[++n]=-9}
                  $1<0 && $1!=stack[n--] {bad=1}
                  {seen[$1]++}
                  END {exit bad || n || NR!=11 || main!=7 || seen[1]!=1 ||
                        seen[2]!=1 || seen[3]!=1 || seen[4]!=1 || seen[5]!=1 ||
                        seen[6]!=1 || seen[9]!=1}
                ' trace
            done
        done
    done
done
for decl in 'template<class T> static int hidden=7;' 'inline static int hidden=7;'; do
    printf 'export module bad;\nexport %s\n' "$decl" > bad.cpp
    if build -c bad.cpp -o bad.o >err 2>&1; then exit 1; fi
    grep -q 'cannot export a static declaration' err
done
echo 'native module template storage passed'
