#!/bin/sh
set -eu
export LC_ALL=C
c=$(realpath "$(command -v "$1")")
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
cd "$d"
build() { "$c" -std=c++26 -fmodules "$@"; }
header() { build -fmodule-header -x c++-header "$1"; }
reject() {
    rc=0
    build -c bad.cpp -o bad.o >err 2>&1 || rc=$?
    test "$rc" -gt 0 && test "$rc" -lt 128 && grep -Eq 'error:.*(redefinition|does not match)' err || { cat err; exit 1; }
}
cat > common.h <<'EOF'
namespace api {
    struct Item { int n; };
    struct Value { int n; } typedef ValueType;
    struct Scale : decltype([](int n) { return n*2; }) {};
    enum class Mode { read=1, write=2 };
    template<class T> struct Box { T x; };
    template<class T> concept Small = sizeof(T)<=8;
    inline int get(Item a) { return a.n; }
}
EOF
echo '#include "common.h"
int adjust(int x=(40+2));
namespace api { inline int choose(int) { return 1; } }' > a.hpp
echo '#include "common.h"
int adjust(int n=(40+2));
namespace api { inline int choose(long) { return 2; } }' > b.hpp
header a.hpp
header b.hpp
cat > use.cpp <<'EOF'
import "a.hpp";
import "b.hpp";
namespace other { struct Item { int n; }; }
static_assert(api::Small<api::Item>);
int adjust(int n) { return n; }
int main() {
    api::Box<api::Item> box{{40}};
    other::Item item{2};
    api::ValueType v{21};
    api::Scale scale;
    if (adjust()!=42 || scale(v.n)!=42) return 1;
    return api::get(box.x)+item.n!=42 || (int)api::Mode::write!=2
        || api::choose(1)!=1 || api::choose(1L)!=2;
}
EOF
build use.cpp -o run
./run
echo '#include "common.h"' > mixed.cpp
cat use.cpp >> mixed.cpp
build mixed.cpp -o mixed
./mixed
echo 'int adjust(int x=(40+3));' > conflict.hpp
header conflict.hpp
echo 'import "a.hpp";
import "conflict.hpp";
int read(){return adjust();}' > bad.cpp
if build -c bad.cpp -o bad.o >err 2>&1; then echo 'merged conflicting defaults'; exit 1; fi
grep -q 'error:.*default argument' err || { cat err; exit 1; }
echo 'int adjust(int x=(40+2)); int adjust(int n=(40+2));
import "a.hpp";' > bad.cpp
if build -c bad.cpp -o bad.o >err 2>&1; then echo 'accepted repeated default argument'; exit 1; fi
grep -q 'error:.*default argument' err || { cat err; exit 1; }
echo 'namespace api { enum class Mode { read=2, write=1 }; }' > mismatch.hpp
header mismatch.hpp
echo 'import "a.hpp";
import "mismatch.hpp";
int main(){ return (int)api::Mode::read; }' > bad.cpp
reject
echo 'import "b.hpp";
namespace api { struct Item { int n; }; }' > bad.cpp
reject
echo '#include "common.h"
#include "common.h"
import "a.hpp";' > bad.cpp
reject
echo 'native header unit ODR tests passed'
