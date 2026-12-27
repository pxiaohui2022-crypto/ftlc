#!/bin/sh
set -eu
export LC_ALL=C
c=$(realpath "$(command -v "$1")")
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
cd "$d"
build() { "$c" -std=c++26 -fmodules "$@"; }
cat > api.cppm <<'EOF'
export module api;
export template<class T> struct Payload {
    T n;
    template<class U> friend int inspect(U const&);
};
template<class X> int inspect(X const& x) { return x.n; }
template<class X> int inspect(X*) { return -1; }
export struct First { friend int tag(void*); };
export struct Second { friend int tag(void*) { return 42; } };
export struct Other { int n; };
EOF
build -c api.cppm -o api.o
cat > main.cpp <<'EOF'
import api;
int main() {
    Payload<int> v{42};
    First a;
    Second b;
    return inspect(v)!=42 || tag(&a)!=42 || tag(&b)!=42;
}
EOF
build main.cpp api.o -o run
./run

# Only a matching declaration is a friend. The pointer overload is not
# reachable by ADL and the generic body is ill-formed for a pointer.
for expr in 'inspect(&v)' 'inspect(other)' '::inspect(v)' 'tag(&other)' 'tag(nullptr)' '::tag(&first)'; do
    cat > bad.cpp <<EOF
import api;
int main() { Payload<int> v{42}; Other other{7}; First first; return $expr; }
EOF
    if build -c bad.cpp -o bad.o >err 2>&1; then echo "accepted $expr"; exit 1; fi
    grep -q 'error:' err || { cat err; exit 1; }
done
echo 'native module friend tests passed'
