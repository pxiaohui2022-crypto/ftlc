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
struct Public {
 template<class T> static T sum(T a, T b) {return a+b;}
 template<class T> T neg(T a) {return -a;}
 template<class T> struct Nested { T x; };
};
constexpr auto ms=std::define_static_array(std::meta::members_of(^^Public,std::meta::access_context::unchecked()));
static_assert(std::meta::is_static_member(ms[0]));
static_assert(!std::meta::is_static_member(ms[1]));
static_assert(!std::meta::is_static_member(ms[2]));
int main() {}
EOF

run <<'EOF'
#include <meta>
struct Public { template<class T> struct Nested { T x; }; };
using Wrapped=Public::Nested<int>;
constexpr auto ty=std::meta::dealias(^^Wrapped);
static_assert(std::meta::is_class_member(ty));
static_assert(std::meta::is_public(ty));
static_assert(std::meta::is_accessible(ty,std::meta::access_context::unprivileged()));
static_assert(std::meta::parent_of(ty)==^^Public);
int main(){}
EOF

run <<'EOF'
#include <meta>
class Hidden {
 template<class T> struct Nested { T x; };
 public: using Wrapped=Nested<int>;
};
constexpr auto ty=std::meta::dealias(^^Hidden::Wrapped);
static_assert(std::meta::is_class_member(ty));
static_assert(std::meta::is_private(ty));
static_assert(!std::meta::is_accessible(ty,std::meta::access_context::unprivileged()));
int main(){}
EOF

run <<'EOF'
#include <meta>
class Hidden {
 template<class T> struct Nested {};
 public: int i;
};
constexpr auto all=std::define_static_array(std::meta::members_of(^^Hidden,std::meta::access_context::unchecked()));
static_assert(std::meta::is_class_template(all[0]));
static_assert(std::meta::is_private(all[0]));
static_assert(!std::meta::is_accessible(all[0],std::meta::access_context::unprivileged()));
int main(){}
EOF

run <<'EOF'
#include <meta>
struct Point { int x; };
constexpr Point marker{4};
inline volatile int live;
struct Widget { static inline int count=0; };
constexpr auto global = std::meta::reflect_object(marker);
constexpr auto state = std::meta::reflect_object(Widget::count);
static_assert(std::meta::is_const(global));
static_assert(std::meta::is_volatile(std::meta::reflect_object(live)));
static_assert(std::meta::is_namespace_member(global));
static_assert(std::meta::has_static_storage_duration(global));
static_assert(std::meta::is_class_member(state));
static_assert(std::meta::is_static_member(state));
static_assert(std::meta::is_public(state));
static_assert(!std::meta::is_namespace_member(state));
static_assert(!std::meta::has_parent(state));
static_assert(!std::meta::has_linkage(state));
int main(){
 static int local;
 constexpr auto obj = std::meta::reflect_object(local);
 static_assert(std::meta::has_static_storage_duration(obj));
 static_assert(!std::meta::is_namespace_member(obj));
}
EOF

run <<'EOF'
#include <meta>
using namespace std::meta;
struct Root { struct Inner { int n; }; using Self = Root; int value; };
struct Left : Root {};
struct Right : Root {};
struct Both : Left, Right {};
struct Protected : protected Root {};
struct Leaf : Protected {
 static_assert(^^Protected::Root::value == ^^::Root::value);
};
struct Hidden : Root { struct Root { int value; }; };
template<class T> struct Base { T data; };
struct Concrete : Base<long> {};
static_assert(^^Both::Root::value == ^^Root::value);
static_assert(^^Left::Self::value == ^^Root::value);
static_assert(^^Left::Inner::n == ^^Root::Inner::n);
static_assert(parent_of(^^Concrete::Base::data) == ^^Base<long>);
static_assert(^^Hidden::Root::value != ^^Root::value);
int main() {}
EOF

for bases in 'private Base' 'First, Second'; do
    cat >bad.cpp <<EOF
#include <meta>
struct Base { int x; };
struct First { struct Base { int x; }; };
struct Second { struct Base { int x; }; };
struct Derived : $bases {};
constexpr auto member = ^^Derived::Base::x;
EOF
    for compiler in "$c" ${REFLECTION_CXX:+"$REFLECTION_CXX"}; do
        if "$compiler" -std=c++26 -freflection -c bad.cpp >reject.log 2>&1; then
            echo "accepted inaccessible or ambiguous nested-name-specifier" >&2
            exit 1
        fi
        grep -q 'error:' reject.log || { cat reject.log; exit 1; }
    done
done

echo 'reflection member access tests passed'
