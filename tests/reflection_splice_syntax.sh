#!/bin/sh
# Definition-time disambiguation, without instantiating the invalid templates.
set -eu
c=$(realpath "$1")
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
cd "$d"
cat >defs.hpp <<'EOF'
namespace N { struct Base { int n; }; }
constexpr auto ns = ^^N;
constexpr auto base = ^^N::Base;
EOF
cat >test.cpp <<'EOF'
#include "defs.hpp"
struct Direct : [:base:] { Direct() : [:base:]{11} {} };
struct Named : N::Base { Named() : typename [:base:](13) {} };
struct Scoped : [:ns:]::Base { Scoped() : [:ns:]::Base{17} {} };
template<auto R> struct Wrapped : typename [:R:] { Wrapped() : typename [:R:]{19} {} };
template<class T, class V> struct Pair {};
int probe();
struct Traits { using value_type = int; template<int N> static constexpr int get() { return N; } };
template<class T> struct Node : Pair<decltype(probe()), typename T::value_type> {
    Node() : Pair<decltype(probe()), typename T::value_type>() {}
};
template<class T> int extract(T* v) {
    typename [:^^T:]::value_type item = 1;
    [:^^Traits:]::value_type a = 2;
    constexpr auto field = ^^T::get;
    return item + a + v->template get<3>() + T::template get<4>() + template [:field:]<5>();
}
int main() {
    Node<Traits> node;
    Direct d;
    Named m;
    Scoped s;
    Wrapped<base> w;
    Traits value;
    return d.n != 11 || m.n != 13 || s.n != 17 || w.n != 19 || extract(&value) != 15;
}
EOF
cat >bad.txt <<'EOF'
struct Bad : public typename [:ns:]::Base {};
template<auto R> struct Bad : private typename [:R:]::Base {};
struct Bad : N::Base { Bad() : typename [:ns:]::Base() {} };
template<class T> void f() { [:^^T:]::value_type val = 0; }
template<class T> void f() { constexpr auto r = ^^T; [:r:]::value_type val = 0; }
template<auto R> void f() { [:R:]::value_type val = 0; }
template<class D> void f(D* d) { d->get<4>(); }
template<class D> void f() { D::get<4>(); }
template<class D> void f() { constexpr auto member = ^^D::get; [:member:]<4>(); }
EOF
for compiler in "$c" ${REFLECTION_CXX:+"$REFLECTION_CXX"}; do
    for opt in -O0 -O3; do
        "$compiler" -std=c++26 -freflection "$opt" -Werror test.cpp -o test
        ./test
        if [ "$compiler" = "$c" ]; then
            "$compiler" --native-link -std=c++26 -freflection "$opt" -Werror test.cpp -o native
            ./native
        fi
    done
    # The right operand can make this a valid comparison. A warning is fine.
    echo 'template<class T> bool compare(T* t) { return t->x < 5 > (0); }' >compare.cpp
    "$compiler" -std=c++26 -freflection -fsyntax-only compare.cpp
    while IFS= read -r source; do
        printf '%s\n' '#include "defs.hpp"' "$source" >bad.cpp
        if "$compiler" -std=c++26 -freflection -fsyntax-only bad.cpp >err 2>&1; then
            echo "unexpected acceptance by $compiler: $source" >&2
            exit 1
        fi
        grep -q 'bad.cpp:2:.*error:' err && ! grep -q 'internal compiler error' err || { cat err >&2; exit 1; }
    done <bad.txt
done
echo 'C++26 splice declaration syntax tests passed'
