#!/bin/sh
set -eu
c=$(realpath "$(command -v "$1")")
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
cd "$d"
run() {
    cat >ok.cpp
    for compiler in "$c" ${REFLECTION_CXX:+"$REFLECTION_CXX"}; do
        "$compiler" -std=c++26 -freflection -O3 -Werror ok.cpp -o run
        ./run
    done
}

run <<'EOF'
#include <meta>
namespace scope { enum Color {red}; struct Cube { enum Side {left}; enum class Kind {A}; }; }
namespace alias=scope;
using Grid=const int[2][3];
using Vol=volatile int[3];
extern "C" { extern int flag; void check(int); }
static_assert(std::meta::has_external_linkage(^^::));
static_assert(std::meta::has_external_linkage(^^alias));
static_assert(std::meta::has_external_linkage(^^volatile scope::Color));
static_assert(std::meta::is_enumerable_type(^^const scope::Color));
static_assert(std::meta::is_namespace_member(^^scope::red));
static_assert(std::meta::is_class_member(^^scope::Cube::left));
static_assert(std::meta::is_public(^^scope::Cube::left));
static_assert(!std::meta::is_class_member(^^scope::Cube::Kind::A));
static_assert(std::meta::parent_of(^^scope::Cube::left)==^^scope::Cube::Side);
static_assert(!std::meta::has_parent(^^flag));
static_assert(!std::meta::has_parent(^^check));
static_assert(std::meta::has_parent(std::meta::parameters_of(^^check)[0]));
static_assert(std::meta::is_const(^^Grid));
static_assert(std::meta::is_volatile(^^Vol));
int main(){}
EOF

run <<'EOF'
#include <meta>
namespace ns { extern "C" {extern int global; int get();} }
static_assert(std::meta::has_c_language_linkage(^^ns::global));
static_assert(std::meta::has_c_language_linkage(^^ns::get));
static_assert(!std::meta::has_parent(^^ns::global));
static_assert(!std::meta::has_parent(^^ns::get));
int main(){}
EOF

run <<'EOF'
#include <meta>
extern "C" int item;
namespace n {int item;}
static_assert(std::meta::has_c_language_linkage(^^item));
static_assert(!std::meta::has_c_language_linkage(^^n::item));
static_assert(std::meta::has_parent(^^n::item));
int main(){}
EOF

run <<'EOF'
#include <meta>
struct B { int value; };
struct D : virtual B { int field; };
constexpr auto base=std::meta::bases_of(^^D,std::meta::access_context::unchecked())[0];
static_assert(std::meta::is_virtual(base));
constexpr auto off=std::meta::offset_of(base);
static_assert(off.bits==0 && off.bytes>0);
int main() {
 D d;
 auto addr=static_cast<const B*>(&d);
 return reinterpret_cast<const char*>(addr)-reinterpret_cast<const char*>(&d)!=off.bytes;
}
EOF

run <<'EOF'
#include <meta>
struct A{char c;alignas(16) int y; int& ref;};
static_assert(std::meta::alignment_of(^^A::y)==16);
static_assert(std::meta::size_of(^^A::ref)==sizeof(int*));
static_assert(std::meta::alignment_of(^^A::ref)==alignof(int*));
static_assert(std::meta::size_of(^^char&)==sizeof(char*));
static_assert(std::meta::alignment_of(^^char&)==alignof(char*));
static_assert(std::meta::size_of(std::meta::reflect_constant(1))==sizeof(int));
static_assert(std::meta::bit_size_of(std::meta::reflect_constant(1))==8*sizeof(int));
int main(){}
EOF

reject() {
    printf '%s\n' '#include <meta>' 'constexpr auto u = std::meta::access_context::unchecked();' "$1" >bad.cpp
    for compiler in "$c" ${REFLECTION_CXX:+"$REFLECTION_CXX"}; do
        if "$compiler" -std=c++26 -freflection -fsyntax-only bad.cpp >err 2>&1; then
            echo "unexpected acceptance by $compiler: $1" >&2
            exit 1
        fi
        grep -q 'error:' err || { cat err >&2; exit 1; }
    done
}

reject 'extern "C" int f(); constexpr auto x=std::meta::parent_of(^^f);'
reject 'extern "C" int v; constexpr auto x=std::meta::parent_of(^^v);'
reject 'constexpr auto x=std::meta::alignment_of(std::meta::reflect_constant(0));'
reject 'struct B{}; struct D : virtual B {virtual int f()=0;}; constexpr auto x=std::meta::offset_of(std::meta::bases_of(^^D,u)[0]);'
echo 'reflection entity and layout query tests passed'
