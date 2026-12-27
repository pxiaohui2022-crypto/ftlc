#!/bin/sh
set -eu
c=$(realpath "$(command -v "$1")")
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
cd "$d"
cat >units.cpp <<'EOF'
module;
#include <meta>
export module units;
namespace inner {
int a;
export int b;
int f();
export int g();
}
export {
    struct Visible { static int x; };
    inline int count = 0;
}
static int file_local;
extern "C++" { void foreign(); }
template<class T> struct Handle { T value; };
static_assert(std::meta::has_module_linkage(^^inner::a));
static_assert(!std::meta::has_module_linkage(^^inner::b));
static_assert(std::meta::has_module_linkage(^^inner::f));
static_assert(std::meta::has_external_linkage(^^inner::g));
static_assert(std::meta::has_module_linkage(^^Handle));
static_assert(!std::meta::has_module_linkage(^^inner));
static_assert(std::meta::has_external_linkage(^^Visible));
static_assert(std::meta::has_external_linkage(^^count));
static_assert(!std::meta::has_module_linkage(^^foreign));
static_assert(!std::meta::has_module_linkage(^^file_local));
static_assert(std::meta::has_internal_linkage(^^file_local));
EOF

cat >part.cpp <<'EOF'
module;
#include <meta>
module units;
static_assert(std::meta::has_module_linkage(^^inner::a));
static_assert(!std::meta::has_module_linkage(^^inner::b));
static_assert(std::meta::has_module_linkage(^^inner::f));
static_assert(std::meta::has_external_linkage(^^inner::g));
static_assert(std::meta::has_external_linkage(^^Visible));
static_assert(std::meta::has_external_linkage(^^count));
static_assert(!std::meta::has_module_linkage(^^foreign));
namespace inner { int f(){return 1;} int g(){return 3;} }
static_assert(std::meta::has_external_linkage(^^inner::g));
static_assert(std::meta::has_module_linkage(^^inner::f));
EOF

cat >client.cpp <<'EOF'
#include <meta>
import units;
static_assert(!std::meta::has_module_linkage(^^inner::b));
static_assert(std::meta::has_external_linkage(^^inner::g));
static_assert(std::meta::has_external_linkage(^^Visible));
static_assert(std::meta::has_external_linkage(^^count));
int main() { return inner::g() != 3; }
EOF

cat >records.cpp <<'EOF'
module;
#include <meta>
export module records;
struct Hidden { int field; static int state; void f(); }; export struct Api { static int state; };
int x; export int y;
void f(); export void g();
static int local_value;
extern "C" int c_function();
static_assert(std::meta::has_module_linkage(^^x));
static_assert(!std::meta::has_external_linkage(^^x));
static_assert(std::meta::has_external_linkage(^^y));
static_assert(!std::meta::has_module_linkage(^^y));
static_assert(std::meta::has_module_linkage(^^f));
static_assert(std::meta::has_external_linkage(^^g));
static_assert(std::meta::has_module_linkage(^^Hidden));
// [basic.link]/5 gives these two members the linkage of their enclosing
// class. GCC 16 does not yet propagate module linkage to them.
#ifdef CHECK_MEMBER_LINKAGE
static_assert(std::meta::has_module_linkage(^^Hidden::state));
static_assert(std::meta::has_module_linkage(^^Hidden::f));
#endif
static_assert(!std::meta::has_module_linkage(^^Hidden::field));
static_assert(std::meta::has_external_linkage(^^Api));
static_assert(std::meta::has_internal_linkage(^^local_value));
static_assert(!std::meta::has_module_linkage(^^local_value));
static_assert(!std::meta::has_module_linkage(^^c_function));
static_assert(std::meta::has_external_linkage(^^c_function));
EOF


build() {
    compiler=$1
    shift
    for unit in records units part client; do
        "$compiler" -std=c++26 -freflection "$@" -c "../$unit.cpp" -o "$unit.o"
    done
    "${CXX:-g++}" units.o part.o client.o -o run
    ./run
}
mkdir ftlc host
(cd ftlc && build "$c" -fmodules -DCHECK_MEMBER_LINKAGE)
if [ -n "${REFLECTION_CXX:-}" ]; then
    (cd host && build "$REFLECTION_CXX" -fmodules-ts)
fi
echo 'reflection module linkage tests passed'
