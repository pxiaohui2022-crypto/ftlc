#!/bin/sh
set -eu
export LC_ALL=C
c=$(realpath "$(command -v "$1")")
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
cd "$d"
build() { "$c" -std=c++26 -fmodules "$@"; }
for decl in \
    'static int local(){return 7;} inline int f(){return local();}' \
    'namespace { int local(){return 7;} } export inline int f(){return local();}' \
    'static constexpr int local(){return 42;} export constexpr int f(){return local();}' \
    'static int storage; export inline int f(){return storage;}' \
    'namespace {int storage=7;} inline int f(){return storage;}' \
    'namespace {enum {token=7};} inline void f(){auto x=token;}' \
    'namespace {struct Item{int n;};} inline int f(){Item x{7};return x.n;}'; do
    printf 'export module invalid;\n%s\n' "$decl" > invalid.cppm
    if build -c invalid.cppm -o invalid.o > err 2>&1; then echo "accepted $decl"; exit 1; fi
    grep -q 'error:.*TU-local' err || { cat err; exit 1; }
done

cat > valid.cppm <<'EOF'
export module valid;
static int helper(){return 42;}
static inline int local(){return helper();}
static constexpr int constant=42;
export int normal(){return local();}
export constexpr int read_constant(){return constant;}
export inline int counter(){static int n=41;return ++n;}
export int value=[]{
    struct Local { inline int get(){return helper();} };
    return Local{}.get();
}();
EOF
cat > main.cpp <<'EOF'
import valid;
static_assert(read_constant()==42);
int main(){return value!=42 || normal()!=42 || counter()!=42;}
EOF
build -c valid.cppm -o valid.o
build main.cpp valid.o -o run
./run
echo 'native module TU-local exposure tests passed'
