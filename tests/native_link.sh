#!/bin/sh
set -eu
c=$(realpath "$1")
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
cd "$d"
mkdir 'lib dir'
cat > 'first file.cpp' <<'EOF'
extern "C" int value(int);
int main(int argc, char** argv) { return !argv[0] || value(argc) != 42; }
EOF
echo 'int add(int x) {return x + 40;}' >add.c
echo 'extern "C" int add(int); extern "C" int value(int x) { return add(x) + 1; }' >value.cpp
cc -fPIC -c add.c -o add.o
ar rcs 'lib dir/libadd.a' add.o
for o in -O0 -O3; do
    "$c" --native-link "$o" 'first file.cpp' value.cpp add.c -o all
    ./all
    "$c" --native-link -c "$o" -fPIC value.cpp -o value.o
    readelf -rW value.o | grep -q 'R_X86_64_PLT32 .*add'
    "$c" --native-link -shared value.o -L 'lib dir' -l add -Wl,-z,defs,-z,text -o 'lib dir/libvalue.so'
    "$c" --native-link "$o" 'first file.cpp' '-Llib dir' -lvalue '-Wl,-rpath,$ORIGIN/lib dir' -o check
    ./check
    if ./check extra; then exit 1; fi
done
if "$c" --native-link -shared -Wl,-z,defs value.cpp -o missing.so 2>err; then exit 1; fi
grep -q add err
if "$c" --native-link 'first file.cpp' -lftlc_missing_input -o missing 2>err; then exit 1; fi
grep -q ftlc_missing_input err
if "$c" --native-link -c value.cpp add.c -o wrong.o 2>err; then exit 1; fi
grep -q 'single source' err
echo 'native link tests passed'
