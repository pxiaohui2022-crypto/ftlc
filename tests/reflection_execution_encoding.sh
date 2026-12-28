#!/bin/sh
set -eu
c=$(realpath "$1")
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
cd "$d"
cat >bytes.h <<'EOF'
#define BYTES "A" "\x41" "\101" "B"
EOF
cat >chars.cpp <<'EOF'
#include <meta>
#include <string_view>
#include "bytes.h"
using namespace std::meta;
struct Alpha { int field; };
extern "C" int read_byte(const char *p, int n) { return (unsigned char)p[n]; }
static_assert((unsigned char)'A' == FIRST);
static_assert((unsigned char)'\x41' == 0x41);
static_assert((unsigned char)'\n' == LF);
static_assert(sizeof("é") == 2 && (unsigned char)"\u00e9"[0] == ACUTE);
static_assert((unsigned char)"é"[0] == ACUTE);
static_assert((unsigned char)R"(A)"[0] == FIRST);
static_assert((unsigned char)"A" u8"B"[0] == 0x41);
static_assert((unsigned char)BYTES[0] == FIRST && (unsigned char)BYTES[3] == FIRST+1);
static_assert((unsigned char)BYTES[1] == 0x41 && (unsigned char)BYTES[2] == 0x41);
static_assert(identifier_of(^^Alpha) == "Alpha" && u8identifier_of(^^Alpha) == u8"Alpha");
static_assert(symbol_of(op_plus) == "+" && u8symbol_of(op_plus) == u8"+");
static_assert(identifier_of(data_member_spec(^^int,{.name="field"})) == "field");
static_assert(u8identifier_of(data_member_spec(^^int,{.name="field"})) == u8"field");
consteval bool convert() {
    exception a(std::string_view("é"), ^^int);
    if (a.u8what()!=u8"é") return false;
    try { throw exception(u8"é", ^^Alpha); }
    catch(const exception& e) {
        return std::string_view(e.what()) == "é" && e.u8what() == u8"é" && e.from() == ^^Alpha;
    }
    return false;
}
static_assert(convert());
consteval bool retained() {
    exception a(u8"\N{GRINNING FACE}", ^^int);
    return a.u8what()==u8"\U0001F600";
}
static_assert(retained());
int main(){
    const char bytes[] = BYTES;
    return read_byte(bytes,0)!=FIRST || read_byte(bytes,3)!=FIRST+1 || read_byte(bytes,1)!=65;
}
EOF
cat >unrepresentable.cpp <<'EOF'
#include <meta>
consteval auto invalid() {
    std::meta::exception e(u8"\U0001F600", ^^int);
    (void)e.what();
    return 0;
}
constexpr auto x = invalid();
EOF
cat >invalid.cpp <<'EOF'
const char* p = "\U0001F600";
EOF
check() {
    compiler=$1
    for encoding in IBM1047 ISO-8859-2; do
        case "$encoding" in
            IBM1047) set -- -DFIRST=193 -DLF=37 -DACUTE=81 ;;
            ISO-8859-2) set -- -DFIRST=65 -DLF=10 -DACUTE=233 ;;
        esac
        for opt in -O0 -O3; do
            "$compiler" -std=c++26 -freflection -fexec-charset="$encoding" "$opt" "$@" -Werror chars.cpp -o bytes
            ./bytes
        done
        for t in invalid unrepresentable; do
            if "$compiler" -std=c++26 -freflection -fexec-charset="$encoding" -fsyntax-only "$t.cpp" >out 2>&1; then
                echo "accepted $t under $encoding" >&2
                exit 1
            fi
        done
        grep -q 'successfully transcoded from UTF-8' out
    done
}
check "$c"
if [ -n "${REFLECTION_CXX:-}" ]; then check "$REFLECTION_CXX"; fi
if "$c" -std=c++26 -fsyntax-only -fexec-charset=unknown invalid.cpp >out 2>&1; then exit 1; fi
if "$c" -std=c++26 -fsyntax-only -finput-charset=IBM1047 invalid.cpp >out 2>&1; then exit 1; fi
