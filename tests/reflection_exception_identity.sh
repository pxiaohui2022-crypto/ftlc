#!/bin/sh
set -eu
c=$(realpath "$1")
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
cd "$d"
cat >msg.cpp <<'EOF'
#include <meta>
#include <string_view>
using namespace std::meta;
consteval bool check(info type) {
    try { (void)is_integral_type(type); }
    catch (const exception& e) {
        return e.from() == ^^std::meta::is_integral_type &&
            std::string_view(e.what()) == "reflection does not represent a type" &&
            e.u8what() == u8"reflection does not represent a type";
    }
    return false;
}
consteval bool bad_name() {
    try { (void)data_member_spec(^^int, {.name="static"}); }
    catch (const exception& e) {
        return e.from() == ^^std::meta::data_member_spec && e.u8what()==u8"name is a keyword";
    }
    return false;
}
static_assert(check(^^::) && bad_name());
EOF
check() { "$1" -std=c++26 -Werror -freflection -fsyntax-only msg.cpp; }
check "$c"
if [ -n "${REFLECTION_CXX:-}" ]; then check "$REFLECTION_CXX"; fi
