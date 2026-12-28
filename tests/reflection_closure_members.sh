#!/bin/sh
set -eu
c=$(realpath "$(command -v "$1")")
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
cd "$d"

cat >closure.cpp <<'EOF'
#include <meta>
using namespace std::meta;
constexpr auto ctx = access_context::current();
namespace Data {
    typedef enum { first, second } Index;
    enum { other };
    typedef struct { int value; } Item;
}
static_assert(members_of(^^Data, ctx).size() == 5);
struct Container { typedef struct { int n; } Entry; };
static_assert(members_of(^^Container, ctx)[0] == dealias(^^Container::Entry));
static_assert(members_of(^^Container, ctx)[1] == ^^Container::Entry);
static_assert(parent_of(dealias(^^Container::Entry)) == ^^Container);
class Private { typedef struct { int n; } Entry; };
static_assert(members_of(^^Private, ctx).size() == 6);

using Plain = decltype([](int x) { return x; });
static_assert(is_operator_function(members_of(^^Plain, ctx)[0]));
static_assert(is_const(^^Plain::operator()));
using Mutable = decltype([](int x) mutable { return x; });
static_assert(!is_const(^^Mutable::operator()));

constexpr auto plus = [base=4](auto value) { return value + base; };
using Plus = decltype(plus);
constexpr auto op = members_of(type_of(^^plus), ctx)[0];
static_assert(is_operator_function_template(op));
static_assert(op == ^^Plus::operator());
static_assert(!can_substitute(op, {^^void}));
constexpr auto specialization = substitute(op, {^^int});
static_assert(is_const(specialization) && template_of(specialization) == op);
static_assert(return_type_of(specialization) == ^^int);
static_assert(plus.template [:op:]<int>(6) == 10);
using Static = decltype([](auto x) static { return x; });
static_assert(is_static_member(^^Static::operator()));
static_assert(is_static_member(^^Static::operator()<int>));
static_assert(!is_const(^^Static::operator()<int>));
using Explicit = decltype([]<int N>() { return N; });
static_assert(return_type_of(substitute(^^Explicit::operator(), {reflect_constant(3)})) == ^^int);
int main(int argc, char**) {
    return plus.template [:op:]<int>(argc) == argc + 4 ? 0 : 1;
}
EOF

cat >bad.cpp <<'EOF'
#include <meta>
using Fn = decltype([](auto x) { return x; });
constexpr auto bad = std::meta::substitute(^^Fn::operator(), {^^void});
EOF
for compiler in "$c" ${REFLECTION_CXX:+"$REFLECTION_CXX"}; do
    "$compiler" -std=c++26 -freflection -O3 closure.cpp -o run
    ./run extra
    if "$compiler" -std=c++26 -freflection -c bad.cpp -o bad.o >bad.log 2>&1; then
        echo "$compiler accepted a void object parameter" >&2
        exit 1
    fi
    grep -q 'error:' bad.log || { cat bad.log >&2; exit 1; }
done
