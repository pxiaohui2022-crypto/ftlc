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
constexpr const char* p = "abc";
constexpr char q[]="abc";
consteval bool check(const char* x) { return std::is_string_literal(x); }
static_assert(std::is_string_literal("abc"));
static_assert(check("abc"));
static_assert(std::is_string_literal(p));
static_assert(std::is_string_literal(p+1));
static_assert(std::is_string_literal(p+3));
static_assert(!std::is_string_literal(q));
static_assert(!check(q+1));
static_assert(!std::is_string_literal(static_cast<const char*>(nullptr)));
static_assert(std::is_string_literal(L"wide"));
static_assert(std::is_string_literal(u8"测试"));
static_assert(std::is_string_literal(u"宽"));
static_assert(std::is_string_literal(U"𝕏"));
static_assert(std::is_string_literal(u"wide"+4));
static_assert(std::is_string_literal(&"xyz"[1]));
int main(){return std::is_string_literal("ok")?0:1;}
EOF

run <<'EOF'
#include <meta>
char data[]="test";
consteval bool local() {char a[]="same"; return std::is_string_literal(a);}
consteval bool check(const char *p) {return std::is_string_literal(p);}
constexpr wchar_t wide[] = L"hi";
static_assert(!check(data));
static_assert(!local());
static_assert(!std::is_string_literal(wide));
static_assert(std::is_string_literal(L"hi"+1));
int main() {}
EOF

# [meta.string.literal]/1.2-1.3: one-past is not a subobject.
# GCC 16 treats these as literal pointers even though they are past the end.
REFLECTION_CXX= run <<'EOF'
#include <meta>
constexpr const char* p = "abc";
static_assert(!std::is_string_literal(p+4));
static_assert(!std::is_string_literal(L"wide"+5));
int main() {}
EOF

reject() {
    printf '%s\n' '#include <meta>' 'constexpr auto u = std::meta::access_context::unchecked();' "$1" >bad.cpp
    for compiler in "$c" ${REFLECTION_CXX:+"$REFLECTION_CXX"}; do
        if "$compiler" -std=c++26 -freflection -fsyntax-only bad.cpp >err 2>&1; then
            echo "unexpected acceptance by $compiler: $1" >&2
            exit 1
        fi
        grep -q 'error:' err || { cat err >&2; exit 1; }
    done
}

reject 'bool check(const char* p) {return std::is_string_literal(p);}'
reject 'const char* p="abc"; constexpr bool v=std::is_string_literal(p);'
reject 'constexpr bool v=std::is_string_literal(nullptr);'
reject 'const volatile char s[]="A"; constexpr bool v=std::is_string_literal(s);'
reject 'constexpr signed char s[]={0}; constexpr bool v=std::is_string_literal(s);'
echo 'reflection literal tests passed'
