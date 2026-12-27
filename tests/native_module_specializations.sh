#!/bin/sh
set -eu
export LC_ALL=C
c=$(realpath "$1")
host=${CXX:-g++}
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
cd "$d"
cat > spec.cpp <<'EOC'
export module spec;
extern "C" int note(int);
export template<class T> int value=0;
template<> int value<int> = note(1);
template<> int value<long> = note(2);
export template<class T> struct S {inline static int n=0;};
template<> struct S<int> {inline static int n=3;};
export template<class T> struct Box {static int n;};
template<> int Box<int>::n=note(4);
export template<class T> int& slot(T){static int n=0;return n;}
template<> int& slot(int v){static int n=note(v);return n;}
export int* addr(int i){
    if(i==0) return &value<int>;
    if(i==1) return &S<int>::n;
    if(i==2) return &Box<int>::n;
    return &slot(5);
}
EOC
cat > use.cpp <<'EOC'
import spec;
extern "C" int note(int);
int main(){
    note(9);
    int *p[]={&value<int>,&S<int>::n,&Box<int>::n,&slot(5)};
    for(int i=0;i<4;++i){
        int expected=i?i+2:1;
        if(p[i]!=addr(i) || *p[i]!=expected)return 1;
        ++*p[i];
        if(*addr(i)!=expected+1)return 2;
    }
    return value<long>!=2;
}
EOC
cat > note.cpp <<'EOC'
#include <cstdio>
extern "C" int note(int n){std::printf("%d,",n);return n;}
EOC
"$host" -c note.cpp -o note.o
for opt in -O0 -O3; do
    for f in spec use; do
        "$host" -std=c++23 -fmodules-ts "$opt" -c "$f.cpp" -o "$f.g.o"
        "$c" -std=c++23 -fmodules "$opt" -c "$f.cpp" -o "$f.f.o"
    done
    for side in f g; do
        nm -g "spec.$side.o" | grep -q ' B _ZW4spec5valueIlE$'
        nm -g "spec.$side.o" | grep -q ' T _ZW4spec4slotIiERiT_$'
        nm -g "use.$side.o" | grep -q ' U _ZW4spec5valueIiE$'
        for user in f g; do
            "$host" "use.$user.o" "spec.$side.o" note.o -o run
            trace=$(./run)
            test "$trace" = '1,2,4,9,5,'
        done
    done
done
echo 'native module specializations passed'
