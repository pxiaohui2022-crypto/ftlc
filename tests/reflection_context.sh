#!/bin/sh
set -eu
c=$(realpath "$(command -v "$1")")
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
cd "$d"
cat >ok.cpp <<'EOF'
#include <array>
#include <tuple>
#include <meta>
struct Record { int x; };
consteval {
    auto fields = std::meta::nonstatic_data_members_of(^^Record, std::meta::access_context::unchecked());
    if (fields.size() != 1 || fields[0] != ^^Record::x) throw 1;
    int n = 0;
    for (int i = 0; i < 4; ++i) n += i;
    if (n != 6) throw 2;
}
struct Checked {
    consteval { if (^^Record == ^^int) throw 3; }
};
consteval bool same(std::meta::info a, std::meta::info b) { return a == b; }
template<class T> constexpr bool is_int() { return ^^T == ^^int; }
constexpr bool other = ^^Record != ^^int;
static_assert(other && same(^^int, ^^int));
int main() {
    constexpr int local = 3;
    consteval { if (local != 3) throw 4; return; }
    constexpr auto type = ^^Record;
    bool folded = type == ^^Record;
    auto real = (type == ^^Record) ? 1.0 : 0.0;
    if consteval { return type != ^^Record; }
    if (!folded || !same(type, ^^Record) || !is_int<int>() || real != 1.0) return 1;
    static constexpr int digits[] = {1, 2};
    constexpr auto& ref = digits;
    constexpr auto pair = std::tuple{3, 4};
    int n = 0;
    template for (constexpr int i : ref) n = 10*n+i;
    template for (auto i : pair) n = 10*n+i;
    template for (constexpr auto i : std::array{5, 6}) n = 10*n+i;
    return n != 123456;
}
EOF
for compiler in "$c" ${REFLECTION_CXX:+"$REFLECTION_CXX"}; do
    "$compiler" -std=c++26 -freflection -O3 -Werror ok.cpp -o run
    ./run
done

reject() {
    printf '%s\n' '#include <meta>' '#include <array>' '#include <tuple>' "$1" >bad.cpp
    for compiler in "$c" ${REFLECTION_CXX:+"$REFLECTION_CXX"}; do
        if "$compiler" -std=c++26 -freflection -fsyntax-only bad.cpp >err 2>&1; then
            echo "unexpected acceptance by $compiler: $1" >&2
            exit 1
        fi
        grep -q 'error:' err || { cat err >&2; exit 1; }
    done
}
reject 'int f() { constexpr auto m = ^^int; return m == ^^int; }'
reject 'constexpr auto m = ^^int; int f() { return m == ^^int; }'
reject 'int f() { return ^^int == ^^int ? 0 : 1; }'
reject 'int f() { if (^^int == ^^int) return 0; return 1; }'
reject 'void f() { bool b = false; b = ^^int == ^^int; }'
reject 'consteval { int n = 4; if (n != 3) throw 1; }'
reject 'int n; consteval { ++n; }'
reject 'void f(int n) { consteval { if (n) throw 1; } }'
reject 'void f() { constexpr int a[] = {1, 2}; consteval { if (a[1] != 2) throw 0; } }'
reject 'void f() { constexpr int a[] = {1, 2}; template for (constexpr auto i : a) {} }'
reject 'void f() { constexpr auto a = std::array{1, 2}; template for (constexpr auto i : a) {} }'
reject 'void f() { constexpr auto a = std::tuple{1, 2}; template for (constexpr auto i : a) {} }'
echo 'reflection and expansion constant-evaluation tests passed'
