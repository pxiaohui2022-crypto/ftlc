#!/bin/sh
set -eu
c=$(realpath "$1")
host=${CXX:-g++}
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
cd "$d"
cat > library.cpp <<'EOF'
int checked(int n) { if (n<0) throw n; return n; }
int host_throw(int);
int pass(int x) { return host_throw(x)+1; }
EOF
cat > main.cpp <<'EOF'
#include <initializer_list>
int checked(int);
int pass(int);
int host_throw(int x) { if (x<0) throw x; return x; }
static int cleanups;
struct Guard { ~Guard() { ++cleanups; } };
template<class T> void check(void (*f)(T), T value) {
    int before=cleanups;
    try { Guard g; f(value); }
    catch (const T& x) {
        if (value==x && cleanups==before+1) return;
    }
    __builtin_trap();
}
int main() {
    if (checked(2)!=2 || pass(2)!=3) return 1;
    for (auto f : {&checked, &pass}) {
        try { f(-7); return 2; }
        catch (int x) { if (x!=-7) return 3; }
    }
EOF
for type in bool char 'signed char' 'unsigned char' short 'unsigned short' int 'unsigned int' \
            long 'unsigned long' 'long long' 'unsigned long long' float double; do
    id=$(echo "$type" | tr ' ' _)
    echo "void emit_$id($type x) { throw x; }" >>library.cpp
    echo "    extern void emit_$id($type);" >>main.cpp
    echo "    check(emit_$id, static_cast<$type>(-7));" >>main.cpp
done
echo '}' >>main.cpp
for opt in -O0 -O3; do
    "$c" --native-link -fnative-cxx "$opt" -c library.cpp -o library.o
    readelf -SW library.o | grep -q '\.rela.eh_frame'
    nm -u library.o | grep -q '__cxa_throw'
    "$host" -shared -Wl,-z,text library.o -o libthrow.so
    "$host" -std=c++20 "$opt" main.cpp -L. -lthrow '-Wl,-rpath,$ORIGIN' -o run
    ./run
done
for body in 'throw;' 'struct S { int x; }; throw S{4};' 'try {throw 1;} catch(int) {}'; do
    echo "void bad() { $body }" >bad.cpp
    if "$c" --native-link -fnative-cxx -c bad.cpp -o bad.o 2>err; then exit 1; fi
    grep -Eq 'unsupported exception type|native exception handler' err
done
echo 'native C++ exception tests passed'
