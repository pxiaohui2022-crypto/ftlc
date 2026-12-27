#!/bin/sh
set -eu
export LC_ALL=C
c=$(realpath "$1")
host=${CXX:-g++}
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
cd "$d"
build() { "$c" -std=c++23 -fmodules "$@"; }
cat > state.cpp <<'EOC'
export module state;
extern "C" int note(int);
static int helper(int n) { return note(n); }
export const int one = helper(1);
export auto two = helper(2);
export inline int count = note(3);
export inline int zero;
export inline constexpr int scale = 7;
export struct Marker {
    int n;
    Marker(int i) : n(i) { note(i); }
    ~Marker() { note(-n); }
};
export inline Marker last{4};
export int* address() { return &count; }
export const int* constant() { return &scale; }
export int modify();
EOC
cat > part.cpp <<'EOC'
module state;
int modify() { return ++count + ++zero; }
EOC
cat > caller.cpp <<'EOC'
import state;
import state;
extern "C" int note(int);
static_assert(scale == 7);
int modify(int n) { return n * 2; }
int main() {
    note(5);
    if (modify(3)!=6 || one!=1 || two!=2 || count!=3 || last.n!=4) return 1;
    if (address()!=&count || constant()!=&scale || zero!=0) return 2;
    return modify()!=5 || count!=4 || zero!=1;
}
EOC
cat > note.cpp <<'EOC'
#include <cstdio>
extern "C" int note(int i){ std::printf("%d,",i); return i; }
EOC
"$host" -c note.cpp -o note.o
for opt in -O0 -O3; do
    for unit in state part caller; do
        "$host" -std=c++23 -fmodules-ts "$opt" -c "$unit.cpp" -o "$unit.g.o"
        build "$opt" -c "$unit.cpp" -o "$unit.f.o"
    done
    for side in g f; do
        nm -g -P "state.$side.o" | grep -q '^_ZGVW5state5count u '
        nm -g -P "state.$side.o" | grep -q '^_ZW5state5count u '
        for client in g f; do
            # Let the consumer or provider supply the first COMDAT definition.
            "$host" "caller.$client.o" "part.$client.o" "state.$side.o" note.o -o test
            log=$(./test)
            test "$log" = '1,2,3,4,5,-4,'
            "$host" "state.$side.o" "part.$client.o" "caller.$client.o" note.o -o test
            log=$(./test)
            test "$log" = '1,2,3,4,5,-4,'
        done
    done
done
reject() {
    message=$1
    shift
    printf '%s\n' "$@" >bad.cpp
    rc=0
    build -c bad.cpp -o bad.o >err 2>&1 || rc=$?
    test "$rc" -gt 0 && test "$rc" -lt 128 && grep -Eq "error:.*$message" err || { cat err; exit 1; }
}
reject helper 'module state;' 'int read(){return helper(0);}'
reject helper 'import state;' 'int main(){return helper(0);}'
reject 'different module' 'import state;' 'extern int count;'
reject 'different module' 'import state;' 'int modify(){return 3;}'
reject 'different module' 'export module other;' 'import state;' 'int modify(){return 3;}'
reject 'redefinition' 'module state;' 'int* address(){return nullptr;}'
reject 'redefinition' 'module state;' 'inline int zero;'
reject 'misplaced' 'import state;' 'export module broken;'
reject 'cannot export' 'export module broken;' 'export static int f(){return 1;}'
cat > secret.cpp <<'EOC'
export module secret;
export int result();
module :private;
import state;
int private_value = one + two;
int result(){return private_value;}
EOC
build -c secret.cpp -o secret.o
echo 'import secret;' > use.cpp
echo 'int main(){return result()!=3;}' >> use.cpp
build use.cpp secret.o state.f.o note.o -o run
log=$(./run)
test "$log" = '1,2,3,4,-4,'
reject 'private module fragment' 'module secret;' 'int x;'
reject 'private_value' 'import secret;' 'int main(){return private_value;}'
echo 'native module ownership tests passed'
