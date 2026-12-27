#!/bin/sh
# Mix independent PIC objects in both directions. Check values and addresses,
# including accesses from another translation unit after optimization.
set -eu
c=$(realpath "$1")
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
cd "$d"
cat > data.c <<'EOF'
int count = 3;
_Alignas(64) int ticks[65536];
int *last = &ticks[65535];
static int hidden = 9;
int *shadow = &hidden;
const char *label = "native";
EOF
cat > step.c <<'EOF'
extern int ticks[];
static int hidden = 1;
extern int hidden;
int step(int i) { extern int count; return (ticks[i] += ++hidden) + count; }
int current(void) { extern int count; return count; }
EOF
cat > host.c <<'EOF'
extern int count, ticks[], *last, *shadow;
extern const char *label;
int step(int), current(void);
int main(void) {
    if (count != 3 || current() != 3 || ticks[65535] != 0 || ((unsigned long)ticks & 63)) return 1;
    if (last != &ticks[65535] || *shadow != 9 || label[2] != 't') return 2;
    count = 11;
    if (current() != 11 || step(65535) != 13 || *last != 2) return 3;
    *last = 4;
    if (step(65535) != 18 || *shadow != 9) return 4;
    return 0;
}
EOF
cat > ns.cpp <<'EOF'
namespace outer::inner { int level = 4; int *p = &level; }
EOF
cat > check.cpp <<'EOF'
namespace outer::inner { extern int level; extern int *p; }
int main() {
    using namespace outer::inner;
    if (p != &level || *p != 4) return 1;
    *p = 7;
    return level != 7;
}
EOF
for opt in -O0 -O3; do
    for f in data step host; do
        cc -fPIC "$opt" -c "$f.c" -o "$f.g.o"
        "$c" --native-object "$opt" -c "$f.c" -o "$f.f.o"
    done
    readelf -SW data.f.o | grep -q '\.bss .*NOBITS'
    test "$(wc -c < data.f.o)" -lt 65536
    readelf -rW data.f.o | grep -q 'R_X86_64_64 .*ticks'
    readelf -rW step.f.o | grep -q 'R_X86_64_GOTPCREL .*count'
    if nm -g data.f.o step.f.o | grep -q ' hidden$'; then exit 1; fi
    for a in g f; do
        for b in g f; do
            cc -shared -Wl,-z,defs,-z,text "data.$a.o" "step.$b.o" -o libstep.so
            for h in g f; do
                cc "host.$h.o" -L. -lstep '-Wl,-rpath,$ORIGIN' -o run
                ./run
            done
        done
    done
    for f in ns check; do
        g++ -std=c++17 -fPIC "$opt" -c "$f.cpp" -o "$f.g.o"
        "$c" --native-link -fnative-cxx "$opt" -c "$f.cpp" -o "$f.f.o"
    done
    g++ ns.g.o check.f.o -o ns1
    g++ ns.f.o check.g.o -o ns2
    ./ns1
    ./ns2
done
if "$c" --native-link -shared -Wl,-z,defs step.f.o -o unresolved.so 2>err; then exit 1; fi
grep -q count err
if "$c" --native-link -shared data.g.o data.f.o -o duplicate.so 2>err; then exit 1; fi
grep -q count err
for decl in 'inline int n=1;' 'int n __attribute__((weak));' 'int n; extern int a __attribute__((alias("n")));'; do
    printf '%s\n' "$decl" >unsupported.cpp
    if "$c" --native-object -c unsupported.cpp -o bad.o 2>err; then exit 1; fi
    grep -q -- '--native-object: unsupported' err
done
echo 'native global data tests passed'
