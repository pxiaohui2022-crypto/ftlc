#!/bin/sh
set -eu
export LC_ALL=C
c=$(realpath "$(command -v "$1")")
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
cd "$d"
build() { "$c" -std=c++26 -fmodules "$@"; }

# Module-private declarations and public declarations in the same namespace
# can refer to each other. A private class is reachable through a return
# type, but its namespace-scope overloads do not all participate in ADL.
cat > core.cppm <<'EOF'
export module core;
export namespace lib { struct Public { int x; }; }
namespace lib {
    inline int adjust(Public p) { return p.x + 1; }
    struct Item {
        int x;
        int get() const { return x; }
        friend int inspect(Item const& i) { return i.x; }
        friend int later(Item const&);
        template<class T> friend int extra(Item const& i, T v) { return i.x + v; }
    };
    inline int later(Item const& i) { return i.x; }
    inline int hidden(Item const& i) { return i.x; }
    inline int operator+(Item const& i, int n) { return i.x + n; }
    template<class T> int secret(T const& i) { return i.x; }
    export inline int read(Item const& i) { return i.x; }
    export inline int compute(Public p) { return adjust(p); }
}
export inline auto make() { return lib::Item{42}; }
export template<class T> struct Box { static constexpr int size = 1; };
template<class T> struct Box<T*> { static constexpr int size = 42; };
EOF
cat > bridge.cppm <<'EOF'
export module bridge;
import core;
export inline auto create() { return make(); }
export inline int compute() { return lib::compute(lib::Public{41}); }
export template<class T> int score() { return Box<T>::size; }
EOF
build -c core.cppm -o core.o
build -c bridge.cppm -o bridge.o
for mode in indirect direct; do
    echo 'import bridge;' > main.cpp
    if [ "$mode" = direct ]; then echo 'import core;' >> main.cpp; fi
    cat >> main.cpp <<'EOF'
namespace lib { template<class T> int visible(T const& i) { return i.x; } }
int main() {
    if (compute() != 42 || score<int*>() != 42 || score<int>() != 1) return 1;
    if (read(create()) != 42 || create().get() != 42) return 2;
    if (inspect(create()) != 42 || later(create()) != 42) return 3;
    if (visible(create()) != 42 || extra(create(),1) != 43) return 4;
}
EOF
    build main.cpp bridge.o core.o -o run
    ./run
    for bad in 'hidden(create())' 'secret(create())' 'create()+1' 'lib::Item{42}.x'; do
        echo 'import bridge;' > bad.cpp
        if [ "$mode" = direct ]; then echo 'import core;' >> bad.cpp; fi
        echo "int main() { return $bad; }" >> bad.cpp
        if build -c bad.cpp -o bad.o > err 2>&1; then echo "unexpectedly accepted $bad"; exit 1; fi
        grep -q 'error:' err
    done
done
echo 'native module reachability tests passed'
