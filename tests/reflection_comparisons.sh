#!/bin/sh
set -eu
c=$(realpath "$(command -v "$1")")
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
cd "$d"

cat >cmp.cpp <<'EOF'
#include <meta>
using namespace std::meta;
struct Key {
    int value;
    auto operator<=>(const Key&) const = default;
};
constexpr auto equal = ^^Key::operator==;
static_assert(is_defaulted(equal) && !is_user_declared(equal) && !is_user_provided(equal));
static_assert(is_noexcept(equal) && !is_deleted(equal));
static_assert(parameters_of(equal).size() == 1 && return_type_of(equal) == ^^bool);
consteval bool in_members() {
    for (auto m : members_of(^^Key, access_context::current()))
        if (m == equal) return true;
    return false;
}
static_assert(in_members());
struct NoCopy {
    bool operator==(const NoCopy&) const = delete;
    auto operator<=>(const NoCopy&) const = default;
    void run() = delete;
};
static_assert(is_deleted(^^NoCopy::run));
static_assert(is_user_declared(^^NoCopy::operator==) && is_deleted(^^NoCopy::operator==));
struct Borrow { int& ref; auto operator<=>(const Borrow&) const = default; };
static_assert(is_deleted(^^Borrow::operator==) && is_deleted(^^Borrow::operator<=>));
struct MayThrow { bool operator==(const MayThrow&) const noexcept(false) = default; };
static_assert(!is_noexcept(^^MayThrow::operator==));
struct Token { ~Token() = delete; };
struct Owner { Token token; };
class Restricted { ~Restricted() = default; };
consteval bool deleted_dtor(info cls) {
    for (auto m : members_of(cls, access_context::unchecked()))
        if (is_destructor(m)) return is_deleted(m);
    throw 0;
}
static_assert(deleted_dtor(^^Owner));
static_assert(!deleted_dtor(^^Restricted));
int main() { return (Key{7} == Key{7} && Key{1} < Key{2}) ? 0 : 1; }
EOF

cat >bad.cpp <<'EOF'
#include <meta>
struct Action { void run(int) = delete; void run(double); };
constexpr auto x = ^^Action::run;
EOF

for compiler in "$c" ${REFLECTION_CXX:+"$REFLECTION_CXX"}; do
    "$compiler" -std=c++26 -freflection -Werror -O3 cmp.cpp -o run
    ./run
    if "$compiler" -std=c++26 -freflection -c bad.cpp -o bad.o >bad.log 2>&1; then
        echo "$compiler accepted an unresolved overloaded name" >&2
        exit 1
    fi
    grep -q 'error:' bad.log || { cat bad.log >&2; exit 1; }
done
