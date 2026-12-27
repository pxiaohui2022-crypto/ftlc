#!/bin/sh
set -eu
export LC_ALL=C
c=$(realpath "$(command -v "$1")")
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
cd "$d"
build() { "$c" -std=c++26 -fmodules "$@"; }

cat > part.cppm <<'EOF'
export module sample:part;
namespace { struct Local { int value; }; }
using Closure = decltype([]{});
static int number=42;
static int constant(){return 42;}
int private_helper(){return 42;}
export template<class F> int apply(F) { return 42; }
export template<class T> int use_lambda(T) { return apply(Closure{}); }
export template<class T> int use_class(T) { Local x{42}; return x.value; }
export template<class T> int use_data(T) { return number; }
export template<class T> int use_function(T) { return constant(); }
export template<class T> int instantiated(T) { return constant(); }
template int instantiated<int>(int);
export template<class T> int ok(T) {
    if constexpr(sizeof(T)>4) return constant();
    static int count=0;
    return ++count + apply([]{}) + private_helper();
}
EOF
cat > api.cppm <<'EOF'
export module sample;
export import :part;
EOF
build -c part.cppm -o part.o
build -c api.cppm -o api.o
cat > main.cpp <<'EOF'
import sample;
int main() { return instantiated(1)!=42 || ok(1)!=85 || ok(1)!=86; }
EOF
build main.cpp api.o part.o -o run
./run
for expr in 'use_lambda(1)' 'use_class(1)' 'use_data(1)' 'use_function(1)' 'ok(1LL)'; do
    printf 'import sample;\nint main() { return %s; }\n' "$expr" > bad.cpp
    if build -c bad.cpp -o bad.o >err 2>&1; then echo "accepted $expr"; exit 1; fi
    grep -q 'error:.*TU-local' err || { cat err; exit 1; }
done
echo 'native module TU-local instantiation tests passed'
