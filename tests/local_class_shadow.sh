#!/bin/sh
set -eu
c=$(realpath "$(command -v "$1")")
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
cd "$d"
export LC_ALL=C
cat > good.cpp <<'EOF'
int main() {
    constexpr int n = 4;
    static int k = 2;
    struct Reader {
        int value;
        explicit Reader(int n) : value(n) {}
        int sum(int k) const { return value + k; }
        int local() const { int n = 9; return n; }
        int outer() const { return n + k; }
    };
    Reader r(8);
    return r.value != 8 || r.sum(5) != 13 || r.local() != 9 ||
           r.outer() != 6 || n != 4 || k != 2;
}
EOF
for opt in -O0 -O3; do
    "$c" -std=c++26 "$opt" good.cpp -o run
    ./run
done
reject() {
    printf 'int main() { %s struct R { int f(%s) { %s return n; } }; R r; return r.f(%s); }\n' \
        "$1" "$2" "$3" "$4" > bad.cpp
    if "$c" -std=c++26 -fsyntax-only bad.cpp 2> err; then
        cat bad.cpp >&2
        exit 1
    fi
    grep -Eq "error: .*($5)" err || { cat err >&2; exit 1; }
}
reject 'constexpr int n = 4;' 'int n, int n' '' '1, 2' 'redefinition'
reject 'constexpr int n = 4;' 'int n' 'int n = 1;' '2' 'redeclaration|shadows a parameter'
reject 'constexpr int n = 4;' '' 'int n = 1; int n = 2;' '' 'redefinition|redeclaration'
reject 'int n = 4;' '' '' '' 'automatic variable|automatic storage'
echo 'local class scope tests passed'
