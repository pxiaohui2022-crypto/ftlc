#!/bin/sh
set -eu
c=$(realpath "$1")
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
cd "$d"

cat >message.cpp <<'EOF'
#include <meta>
#include <string>
#include <string_view>
struct Ticket { int id; };
consteval void describe(std::meta::info type) {
    auto msg = std::string("field: ");
    for (auto m : nonstatic_data_members_of(type, std::meta::access_context::unchecked()))
        msg += display_string_of(m);
    __builtin_constexpr_diag(16, std::string_view("record"), msg);
}
consteval {
    describe(^^Ticket);
    __builtin_constexpr_diag(0, "", u8"café");
}
constexpr int f(int value) {
    if (value == 1) __builtin_constexpr_diag(0, "assert", "checked");
    return value;
}
static_assert(f(1) == 1);
int main(int argc, char**) {
    int i = 0;
    __builtin_constexpr_diag(++i, "", "runtime");
    return i + f(argc) - argc;
}
EOF
cat >warning.cpp <<'EOF'
consteval { __builtin_constexpr_diag(1, "warn", "compile time"); }
EOF
cat >error.cpp <<'EOF'
constexpr int f(){ __builtin_constexpr_diag(2, "error", "static assertion"); return 1; }
static_assert(f());
EOF
cat >invalid.cpp <<'EOF'
consteval { __builtin_constexpr_diag(3, "", "invalid level"); }
EOF
check() {
    compiler=$1
    for opt in -O0 -O3; do
        "$compiler" -std=c++26 -freflection "$opt" -Werror message.cpp -o a.out 2>out || { cat out; exit 1; }
        ./a.out
        grep -Fq 'message.cpp:12:' out
        grep -Fq 'note: constexpr message: field: Ticket::id [record]' out
        grep -Fq 'note: constexpr message: café' out
        grep -Fq 'note: constexpr message: checked [assert]' out
        if grep -Fq 'constexpr message: runtime' out; then exit 1; fi
    done
    "$compiler" -std=c++26 -freflection -fsyntax-only warning.cpp 2>out
    grep -Fq 'warning: constexpr message: compile time [warn]' out
    if "$compiler" -std=c++26 -freflection -Werror -fsyntax-only warning.cpp 2>out; then exit 1; fi
    if "$compiler" -std=c++26 -freflection -fsyntax-only error.cpp 2>out; then exit 1; fi
    grep -Fq 'error: constexpr message: static assertion [error]' out
    if "$compiler" -std=c++26 -freflection -fsyntax-only invalid.cpp 2>out; then exit 1; fi
    grep -Fq '0, 1, 2, 16, 17 or 18' out
}
check "$c"
"$c" -std=c++26 -freflection --diagnostics-format=json -w -fsyntax-only message.cpp 2>out
grep -Fq '"severity":"note"' out
if [ -n "${REFLECTION_CXX:-}" ]; then check "$REFLECTION_CXX"; fi
