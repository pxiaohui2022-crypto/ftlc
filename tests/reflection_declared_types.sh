#!/bin/sh
set -eu
c=$(realpath "$(command -v "$1")")
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
cd "$d"
cat >types.cpp <<'EOF'
#include <meta>
using namespace std::meta;
auto &pending(int);
decltype(auto) later();
struct C {
    C();
    C(const C&);
    ~C();
    auto result(long);
};

consteval bool known(info fn, bool result) {
    try {
        if (result) return_type_of(fn);
        else type_of(fn);
    } catch (std::meta::exception&) { return false; }
    return true;
}
static_assert(!known(^^pending, true));
static_assert(!known(^^later, false));
static_assert(!known(^^C::result, true));
static_assert(type_of(parameters_of(^^C::result)[0]) == ^^long);
auto ready(long value) { return value; }
static_assert(return_type_of(^^ready) == ^^long);
void take(C arg, const C copy, C& ref) {
    static_assert(type_of(^^arg) == ^^C);
    static_assert(type_of(^^copy) == ^^const C);
    static_assert(type_of(^^ref) == ^^C&);
    static_assert(type_of(parameters_of(^^take)[1]) == ^^C);
}

enum Open {
    a = 1L, b,
    check = (type_of(^^a) == ^^long) && (type_of(^^Open::b) == ^^long)
};
enum class Fixed : unsigned short {
    c, d,
    check = (type_of(^^Fixed::c) == ^^unsigned short) && (type_of(^^d) == ^^unsigned short)
};
static_assert(check == 1 && int(Fixed::check) == 1);
static_assert(type_of(^^b) == ^^Open);
static_assert(type_of(^^Fixed::c) == ^^Fixed);
int main() {}
EOF
for compiler in "$c" ${REFLECTION_CXX:+"$REFLECTION_CXX"}; do
    "$compiler" -std=c++26 -freflection -O3 -Werror types.cpp -o run
    ./run
    for query in type_of return_type_of; do
        cat >bad.cpp <<EOF
#include <meta>
auto pending(int);
constexpr auto ty = std::meta::$query(^^pending);
EOF
        if "$compiler" -std=c++26 -freflection -c bad.cpp >out 2>&1; then
            echo "accepted $query on an undeduced return type" >&2
            exit 1
        fi
        grep -q 'error:' out || { cat out; exit 1; }
    done
done
echo 'declared type reflection tests passed'
