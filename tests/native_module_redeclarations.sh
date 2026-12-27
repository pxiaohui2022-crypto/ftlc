#!/bin/sh
set -eu
export LC_ALL=C
c=$(realpath "$(command -v "$1")")
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
cd "$d"
build() { "$c" -std=c++26 -fmodules "$@"; }
cat > declarations.cppm <<'EOF'
export module declarations;
namespace reserved {}
namespace lib { extern "C++" int compute(); }
extern "C++" int choose();
int internal();
struct Hidden { int n; };
export typedef struct Hidden Hidden;
export using View=Hidden;
export struct Public { int n; };
export typedef struct Public Public;
EOF
build -c declarations.cppm -o declarations.o
cat > good.cpp <<'EOF'
import declarations;
namespace outer {
    int reserved;
    struct Public p;
}
extern "C++" int choose();
char choose(int);
char compute();
char internal();
int main(){
    Hidden first{40};
    View second{2};
    return first.n+second.n!=42;
}
EOF
build good.cpp declarations.o -o run
./run
for decl in 'struct Hidden h;' 'struct View v;' 'int reserved;' 'struct reserved {};' \
            'char choose();' 'static int choose();' 'namespace lib { char compute(); }' \
            'struct Record { int n; }; extern "C++" Record choose();'; do
    printf 'import declarations;\n%s\n' "$decl" > bad.cpp
    if build -c bad.cpp -o bad.o >err 2>&1; then echo "accepted $decl"; exit 1; fi
    grep -q 'error:' err || { cat err; exit 1; }
done
echo 'native module redeclaration tests passed'
