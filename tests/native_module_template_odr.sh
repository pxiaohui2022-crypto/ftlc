#!/bin/sh
set -eu
export LC_ALL=C
c=$(realpath "$1")
host=${CXX:-g++}
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
cd "$d"
build() { "$c" -std=c++23 -fmodules "$@"; }
cat > base.cpp <<'EOC'
export module api:base;
export template<class T> struct Box;
export template<class T> struct Count { static int n; };
export template<class T> using Alias=T;
export template<class T> extern int first;
export template<class T> int value(T t);
export template<class T> int twice(T t){return 2*t;}
EOC
cat > api.cpp <<'EOC'
export module api;
export import :base;
export int measure();
export int read_first();
template<class T> static int n=1;
template<class T> static int& local(){static int m=2;return m;}
export int* slot(){return &n<int>;}
export int* state(){return &local<int>();}
EOC
cat > first.cpp <<'EOC'
module api;
template<class U> int first=4;
int read_first(){return first<int>;}
EOC
cat > impl.cpp <<'EOC'
module api;
template<class U> struct Box {U t;};
template<class U> struct Count;
template<class U> using Alias=U;
template<class U> int Count<U>::n=3;
template<class U> int value(U x){return x+1;}
template<class T> static int n=3;
template<class T> static int& local(){static int m=4;return m;}
int measure(){
    if(slot()==&n<int> || state()==&local<int>() || *slot()!=1 || *state()!=2 ||
       n<int>!=3 || local<int>()!=4) return -1;
    Box<Alias<int>> b{Count<int>::n};
    return value(b.t)+twice(2);
}
EOC
cat > user.cpp <<'EOC'
import api;
template<class U> int twice(U* u){return *u;}
template<class T> struct Count<T*> {static constexpr int k=1;};
template<> struct Count<long> {static constexpr int k=2;};
int main(){
    int k=7;
    return measure()!=8 || read_first()!=4 || twice(&k)!=7 || twice(k)!=14 ||
           Count<int*>::k!=1 || Count<long>::k!=2;
}
EOC
for f in base api impl user; do
    "$host" -std=c++23 -fmodules-ts -c "$f.cpp" -o "$f.g.o"
    build -c "$f.cpp" -o "$f.f.o"
done
build -c first.cpp -o first.f.o
for side in f g; do
    for user in f g; do
        for owner in f g; do
            "$host" "user.$user.o" "impl.$side.o" first.f.o "api.$owner.o" base.f.o -o run
            ./run
        done
    done
done
reject() {
    printf '%s\n%s\nint test(){return 1;}\n' "$1" "$2" > bad.cpp
    if build -c bad.cpp -o bad.o >err 2>&1; then exit 1; fi
    grep -Eq 'different module|redefinition of function template' err
}
for decl in 'template<class U> struct Box{U t;};' \
            'template<class U> struct Count;' \
            'template<class U> int Count<U>::n=4;' \
            'template<class U> int first=4;' \
            'template<class U> using Alias=U;' \
            'template<class U> int value(U x){return 1;}' \
            'template<class U> int twice(U);' \
            'template<class U> int twice(U u){return 3*u;}'; do
    reject 'import api;' "$decl"
    reject 'export module other; import api;' "$decl"
done
reject 'module api;' 'template<class U> int twice(U u){return 3*u;}'
echo 'native module template declaration tests passed'
