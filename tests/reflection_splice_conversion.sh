#!/bin/sh
# Converted operands, dependent signatures and return type deduction.
set -eu
c=$(realpath "$(command -v "$1")")
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
cd "$d"
cat >use.cpp <<'EOF'
#include <meta>
using namespace std::meta;
struct Host { using type = long; int code; };
struct Token { info target; consteval operator info() const { return target; } };
constexpr info ref = ^^int;
struct Handle { consteval operator const info&() const { return ref; } };
struct Long { consteval operator info() { return ^^long; } };
template<info R> auto identity(typename [:R:] n) { return n; }
template<info R> auto nested(typename [:R:]::type n) { return n + 1; }
template<typename T> auto mapped(T v) -> [:^^T == ^^int ? ^^char : info{}:] { return v; }
template<typename T> auto unresolved();
template<typename T> auto twice(T v) { return v + v; }
template<typename T> struct Box {};
consteval bool domain(info arg) {
    try { can_substitute(^^Box, {arg}); }
    catch (std::meta::exception&) { return false; }
    return true;
}
consteval bool valid(info t) {
    try { substitute(^^unresolved, {t}); }
    catch (std::meta::exception&) { return false; }
    return true;
}
static_assert(!domain(^^Host::~Host));
static_assert(!valid(^^char));
static_assert(!can_substitute(^^unresolved, {^^long}));
static_assert(can_substitute(^^twice, {^^int}));
static_assert(return_type_of(substitute(^^twice, {^^double})) == ^^double);
static_assert(sizeof(mapped(2)) == 1);
using X = [:Handle{}:];
static_assert(sizeof(X) == sizeof(int));
int main() {
    Host h{7};
    Long l;
    typename [:l:] i = h.[:Token{^^Host::code}:];
    return identity<^^int>(i) != 7 || nested<^^Host>(i) != 8 || mapped(4) != 4;
}
EOF
cat >bad.txt <<'EOF'
struct T { explicit consteval operator info() { return ^^long; } }; using R = [:T{}:];
struct T { consteval operator info() { return info{}; } }; using R = [:T{}:];
struct T { constexpr operator int() { return 3; } }; using R = [:T{}:];
template<info R> int f(typename [:R:]); int n = f<info{}>(1);
template<class T> auto f(); constexpr auto m = ^^f<int>;
template<class T> decltype(auto) f(); constexpr auto m = substitute(^^f, {^^int});
template<class T> auto f() { static_assert(sizeof(T) == 1); return T{}; } constexpr bool m = can_substitute(^^f, {^^long});
EOF
for compiler in "$c" ${REFLECTION_CXX:+"$REFLECTION_CXX"}; do
    for opt in -O0 -O3; do
        "$compiler" -std=c++26 -freflection -Werror "$opt" use.cpp -o use
        ./use
        if [ "$compiler" = "$c" ]; then
            "$compiler" --native-link -std=c++26 -freflection -Werror "$opt" use.cpp -o native
            ./native
        fi
    done
    while IFS= read -r declaration; do
        printf '%s\n' '#include <meta>' 'using namespace std::meta;' "$declaration" >bad.cpp
        if "$compiler" -std=c++26 -freflection -fsyntax-only bad.cpp >err 2>&1; then
            echo "accepted invalid splice in $declaration" >&2
            exit 1
        fi
        grep -q 'bad.cpp:3:.*error:' err && ! grep -q 'internal compiler error' err || { cat err >&2; exit 1; }
    done <bad.txt
done
echo 'C++26 splice conversion and template deduction tests passed'
