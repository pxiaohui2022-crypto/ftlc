#!/bin/sh
set -eu
c=$(realpath "$(command -v "$1")")
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
cd "$d"

cat >ok.cpp <<'EOF'
#include <meta>
using namespace std::meta;
struct Pending;
union IncompleteUnion;
struct Base {
protected:
    int x;
    int read() const { return x; }
};
struct Derived : Base {
    void unused() {
        static_assert(is_protected(^^Derived::x));
        static_assert(is_protected(^^Base::read));
        static_assert(parent_of(^^x) == ^^Base);
        int x = 0;
        static_assert(is_variable(^^x));
    }
};
struct Item {
    int i;
    static constexpr int scale = 3;
    constexpr int fetch() const { return i; }
    constexpr int product() const {
        static_assert([:^^scale:] == 3);
        return this->[:^^i:] * this->[:^^Item:]::fetch();
    }
};
static_assert(Item{5}.product() == 25);
static_assert(is_base_of_type(^^Pending, ^^const Pending));
static_assert(!is_base_of_type(^^Pending, ^^Base));
static_assert(!is_virtual_base_of_type(^^Base, ^^IncompleteUnion));
static_assert(!is_convertible_type(^^void, ^^Pending[]));
static_assert(is_same_type(^^Pending, ^^Pending));
static_assert(is_pointer_type(^^Pending*));
namespace api { inline namespace v { void use(); } }
static_assert(is_function(^^api::use));
void g();
void check() {
    void g();
    static_assert(is_function(^^::g));
    static int local;
    static_assert(is_variable(^^local));
}
int main() { return Item{4}.product() != 16; }
EOF

for compiler in "$c" ${REFLECTION_CXX:+"$REFLECTION_CXX"}; do
    "$compiler" -std=c++26 -freflection -O3 -Werror ok.cpp -o run
    ./run
done

# [namespace.udecl]/17 makes this using-declarator reflection-transparent.
# GCC 16 rejects the explicit using-declaration, unlike the implicit one above.
cat >transparent.cpp <<'EOF'
#include <meta>
namespace api { inline namespace v { void use(); } using v::use; }
static_assert(^^api::use == ^^api::v::use);
EOF
"$c" -std=c++26 -freflection -Werror -c transparent.cpp -o transparent.o

reject() {
    cat >bad.cpp <<EOF
#include <meta>
using namespace std::meta;
$1
EOF
    for compiler in "$c" ${REFLECTION_CXX:+"$REFLECTION_CXX"}; do
        if "$compiler" -std=c++26 -freflection -c bad.cpp -o bad.o >bad.log 2>&1; then
            echo "$compiler accepted $1" >&2
            exit 1
        fi
        grep -q 'error:' bad.log || { cat bad.log >&2; exit 1; }
        if [ "$compiler" = "$c" ]; then
            grep -q "$2" bad.log || { cat bad.log >&2; exit 1; }
        fi
    done
}
reject 'void g(int); void f() { void g(int); constexpr auto r = ^^g; }' 'block-scope extern'
reject 'int n; void f() { extern int n; constexpr auto r = ^^n; }' 'block-scope extern'
reject 'template<class T> consteval void f() { extern int a[2]; auto r = ^^a; } consteval { f<int>(); }' 'block-scope extern'
reject 'struct X { X() { int i; constexpr auto r = return_type_of(parent_of(^^i)); } };' 'no return type'
reject 'struct X { ~X() { int i; constexpr auto r = type_of(parent_of(^^i)); } };' 'no type'
reject 'struct X { int x; int unused() { return [:^^x:]; } };' 'does not denote a member'
reject 'struct A { int x; }; struct B : A { using A::x; }; constexpr auto r = ^^B::x;' 'using-declaration'
reject 'namespace a { void f(); } namespace b { using a::f; } constexpr auto r = ^^b::f;' 'using-declaration'
reject 'struct X; struct B {}; constexpr auto r = is_base_of_type(^^B, ^^const X);' 'complete type'
reject 'struct X; constexpr auto r = is_virtual_base_of_type(^^X, ^^X);' 'complete type'
reject 'struct X; constexpr auto r = is_standard_layout_type(^^X[3]);' 'complete type'
reject 'struct X; constexpr auto r = is_nothrow_invocable_type(^^int, {^^X[2]});' 'complete type'
reject 'struct X; constexpr auto r = is_assignable_type(^^X, ^^X&);' 'complete type'
reject 'struct X; constexpr auto r = is_convertible_type(^^X, ^^void);' 'complete type'
