#!/bin/sh
set -eu
export LC_ALL=C
c=$(realpath "$(command -v "$1")")
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
cd "$d"
build() { "$c" -std=c++26 -fmodules "$@"; }
header() { build -fmodule-header -x c++-header "$1"; }
cat > api.hpp <<'EOF'
struct alignas(16) Item { int n; };
struct Base {};
struct Child : decltype(Base{}) {};
struct Value { inline int read(); };
int Value::read() { return 40; }
inline int read();
int read() { return 2; }
namespace { int hidden() { return 42; } }
extern int from_main;
static int local = 4;
constexpr int width = 16;
template<class T> int add(T a, T b) { return a+b; }
EOF
header api.hpp
cat > use.cpp <<'EOF'
import "api.hpp";
static_assert(alignof(Item)==width);
int from_main = 38;
int main() {
    Value v;
    return add(v.read(), read())!=42 || from_main+local!=42;
}
EOF
build use.cpp -o use
./use
for decl in 'int x;' 'int x=42;' 'extern const int x=42;' 'thread_local int x;' \
            'struct Rec { int n; } object{42};' 'namespace api { int values[2]={1,2}; }' \
            'struct S { static int x; }; int S::x=42;' 'int get(){return 42;}' \
            'struct S { int get(); }; int S::get(){return 42;}' 'struct S { S(); }; S::S(){}' \
            'template<class T> int value=1; template<> int value<int> = 2;'; do
    echo "$decl" > bad.hpp
    rc=0
    header bad.hpp >err 2>&1 || rc=$?
    if test "$rc" -eq 0 || test "$rc" -ge 128 || ! grep -q 'error:.*inline' err; then
        echo "$decl"
        cat err
        exit 1
    fi
done
echo 'native header unit definition checks passed'
