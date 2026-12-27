#!/bin/sh
set -eu
export LC_ALL=C
c=$(realpath "$(command -v "$1")")
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
cd "$d"
build() { "$c" -std=c++26 -fmodules "$@"; }

echo 'module;
#include <span>
export module words;
export constexpr int answer=42;' > words.cppm
build -c words.cppm -o words.o
for mode in standard private; do
    if [ "$mode" = standard ]; then
        echo 'import std;' >preamble
    else
        printf '#include <span>\nimport words;\n' >preamble
    fi
    cat preamble >main.cpp
    cat >>main.cpp <<'EOF'
#define COPY __builtin_memcpy
static_assert(__builtin_popcount(42u)==3);
template<class T> T duplicate(T value) {
    T result{};
    COPY(&result, &value, sizeof(T));
    return result;
}
int main() {
    unsigned int n=42;
    unsigned int result=0;
    ::__builtin_memcpy(&result,&n,sizeof(n));
    if (result!=42 || duplicate(42)!=42) return 1;
    char text[5];
    __builtin_memset(text,'a',4);
    text[4]=0;
    if (__builtin_strlen(text)!=4 || __builtin_memcmp(text,"aaaa",4)) return 2;
    __builtin_memmove(text+1,text,3);
    return text[3]!='a' || __builtin_abs(-42)!=42;
}
EOF
    build main.cpp words.o -o run
    ./run
    for expr in 'memcpy(&i,&j,sizeof(i))' '::memset(&i,0,sizeof(i))' 'strlen("a")' 'abs(-42)'; do
        cat preamble >bad.cpp
        echo "int main() { int i=1,j=0; __builtin_memcpy(&j,&i,sizeof(j)); $expr; }" >>bad.cpp
        if build -c bad.cpp -o bad.o >err 2>&1; then echo "accepted $expr"; exit 1; fi
        grep -q 'not visible' err || { cat err; exit 1; }
    done
    cat preamble >bad.cpp
    echo 'int main() { return __builtin_missing_function(1); }' >>bad.cpp
    if build -c bad.cpp -o bad.o >err 2>&1; then exit 1; fi
    grep -q "error:.*__builtin_missing_function" err || { cat err; exit 1; }
done
echo 'native module builtin tests passed'
