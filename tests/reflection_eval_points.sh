#!/bin/sh
set -eu
c=$(realpath "$(command -v "$1")")
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
cd "$d"

cat >points.cpp <<'EOF'
#include <meta>
using namespace std::meta;
consteval info get_ns(info a = current_namespace()) { return a; }
consteval info get_class(info a = current_class()) { return a; }
consteval info get_scope(info a = access_context::current().scope()) { return a; }
namespace Outer {
    struct A {
        static_assert(get_class() == ^^A);
        static_assert(get_scope() == ^^A);
        info ns = current_namespace();
    };
    int test();
}
namespace Caller {
    static_assert(get_ns() == ^^Caller);
    static_assert(Outer::A{}.ns == ^^Caller);
}
auto Outer::test() -> typename [: current_namespace() == ^^Outer ? ^^int : ^^void :] { return 1; }
consteval bool recover() {
    try { current_class(); }
    catch (const std::meta::exception& e) { return e.from() == ^^current_class; }
    return false;
}
static_assert(recover());
struct Base { info owner = current_function(); };
struct Pair : Base { Base member; };
consteval bool check() {
    constexpr Pair by_list{};
    constexpr Pair defaulted;
    return by_list.owner == ^^check && by_list.member.owner == ^^check &&
        is_constructor(defaulted.owner) && parent_of(defaulted.owner) == (^^Base) &&
        is_constructor(defaulted.member.owner) && parent_of(defaulted.member.owner) == ^^Base;
}
static_assert(check());
struct Empty { access_context where = access_context::current(); };
consteval Empty make(Empty e = {}) { return e; }
static_assert(make().where.scope() == ^^::);
struct Count {
    int n;
    consteval Count(int x) : n(x) {}
    access_context where = access_context::current();
};
constexpr Count count{42};
static_assert(count.n == 42 && is_constructor(count.where.scope()));
void enclosing() {
    auto f = [] { static_assert(parent_of(current_class()) == ^^enclosing); };
}
EOF

for compiler in "$c" ${REFLECTION_CXX:+"$REFLECTION_CXX"}; do
    "$compiler" -std=c++26 -freflection -c points.cpp -o points.o
    for invalid in 'constexpr auto c = current_class();' 'constexpr auto f = current_function();' \
        'int dynamic(); Count bad{dynamic()};' 'int f(int x) { return Count(x).n; }'; do
        printf '#include "points.cpp"\n%s\n' "$invalid" >bad.cpp
        if "$compiler" -std=c++26 -freflection -c bad.cpp -o bad.o >bad.log 2>&1; then
            echo "$compiler accepted $invalid" >&2
            exit 1
        fi
        grep -q 'error:' bad.log || { cat bad.log >&2; exit 1; }
    done
done
