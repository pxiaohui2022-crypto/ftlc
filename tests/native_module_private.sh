#!/bin/sh
set -eu
export LC_ALL=C
c=$(realpath "$(command -v "$1")")
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
cd "$d"
build() { "$c" -std=c++26 -fmodules "$@"; }
reject() {
    pat=$1
    shift
    rc=0
    build "$@" >err 2>&1 || rc=$?
    test "$rc" -gt 0 && test "$rc" -lt 128 && grep -Eq "error:.*($pat)" err || { cat err; exit 1; }
}

# The private fragment has its own definition domain. Its imports are needed
# for code generation of a precompiled provider, never for the importer.
cat > provider.cppm <<'EOF'
export module provider;
export inline int helper(int n) { return n; }
EOF
cat > facade.cppm <<'EOF'
export module facade;
export template<class T> int forward(T t) { return helper(t); }
export int use();
module :private;
import provider;
int use() { return helper(42); }
EOF
cat > main.cpp <<'EOF'
import facade;
namespace app {
    struct X { int n; };
    int helper(X t) { return t.n; }
}
int main() { return use() != 42 || forward(app::X{42}) != 42; }
EOF
echo 'import facade;
int main() { return forward(42); }' > bad.cpp
build -c provider.cppm -o provider.o
build -c facade.cppm -o facade.o
build --precompile facade.cppm -o facade.pcm
build -c facade.pcm -o cached.o
mv .ftlc-modules/provider.fmi provider.saved
for mode in ordinary cached; do
    if [ "$mode" = cached ]; then set -- -fmodule-file=facade=facade.pcm; obj=cached.o
    else set --; obj=facade.o; fi
    build "$@" main.cpp "$obj" provider.o -o run
    ./run
    reject 'helper' "$@" -c bad.cpp -o bad.o
done
reject 'compiled interface' -c facade.pcm -o missing.o
echo 'export int changed();' >>provider.cppm
build -c provider.cppm -o changed.o
reject 'stale precompiled module' -c facade.pcm -o stale.o
for decl in 'export inline int f();' 'inline int f();' 'export constexpr int f();'; do
    signature=${decl#export }
    printf 'export module broken;\n%s\nmodule :private;\n%s\n' "$decl" "${signature%;} {return 1;}" >broken.cppm
    reject 'before the private module fragment' -c broken.cppm -o bad.o
done
echo 'export module broken;
export inline int f();' >broken.cppm
reject 'not defined in this module unit' -c broken.cppm -o bad.o

# Both a global module fragment include and a non-reexported header unit
# supply a prelude to the inline definition, not to its caller.
build -x c++-system-header vector
for kind in global unit; do
    if [ "$kind" = global ]; then
        printf 'module;\n#include <vector>\nexport module store;\n'
    else
        printf 'export module store;\nimport <vector>;\n'
    fi >store.cppm
    echo 'export inline int answer() { std::vector<int> v{42}; return v.front(); }' >>store.cppm
    build -c store.cppm -o store.o
    for expr in 'std::vector<int> a;' 'using std::vector;' 'std::printf("");' '::printf("");' \
        'using namespace std; vector<int> v;'; do
        printf 'import store;\nint main(){ %s }\n' "$expr" >leak.cpp
        reject 'not visible' -c leak.cpp -o bad.o
    done
    echo '#include <cstdio>
import store;
int main(){ std::vector<int> a; }' >leak.cpp
    reject 'not visible' -c leak.cpp -o bad.o
    echo '#include <array>
import store;
int main(){ std::vector<int>* p=nullptr; return p!=nullptr; }' >leak.cpp
    reject 'not visible' -c leak.cpp -o bad.o
    echo 'import store;
namespace app {
    namespace std { int local() { return 42; } }
    int f() { return std::local(); }
}
int main(){return answer()!=42 || app::f()!=42;}' >user.cpp
    build user.cpp store.o -o run
    ./run
    echo '#include <vector>
import store;
int main(){std::vector<int> v{42}; return v.front()!=answer();}' >user.cpp
    build user.cpp store.o -o run
    ./run
done
echo '#include <queue>
import store;
int main(){ std::vector<int> v{42}; return v.front()!=answer(); }' >user.cpp
build user.cpp store.o -o run
./run
echo 'export module subset;
import std;
export using std::vector;
export using std::strlen;
using std::string;' >subset.cppm
build -c subset.cppm -o subset.o
echo 'import subset;
int main(){ vector<int> v{3}; return v.front()!=strlen("abc"); }' >user.cpp
build user.cpp subset.o -o run
./run
for expr in 'std::vector<int> v;' 'string s;'; do
    printf 'import subset;\nint main(){ %s }\n' "$expr" >leak.cpp
    reject 'not visible' -c leak.cpp -o bad.o
done
echo 'native private module tests passed'
