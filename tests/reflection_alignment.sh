#!/bin/sh
set -eu
c=$(realpath "$(command -v "$1")")
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
cd "$d"
cat >layout.cpp <<'EOF'
#include <meta>
#include <type_traits>
using namespace std::meta;

struct [[gnu::packed]] Packet { char code; unsigned long payload; };
struct Single { char code; int value __attribute__((packed)); };
#pragma pack(push, 2)
struct Two { char code; long long value; };
#pragma pack(pop)
struct Natural { alignas(32) int value; int flags : 3; };
alignas(64) extern long storage[];
static_assert(alignment_of(^^Packet::payload) == 1);
static_assert(alignment_of(^^Single::value) == 1);
static_assert(alignment_of(^^Two::value) == 2);
static_assert(alignment_of(^^Natural::value) == 32);
static_assert(alignment_of(^^storage) == 64);
static_assert(size_of(^^Packet::payload) == sizeof(unsigned long));
static_assert(std::alignment_of<long long>::value == alignment_of(^^long long));

consteval bool aligned(info obj) {
    try { alignment_of(obj); }
    catch (std::meta::exception&) { return false; }
    return true;
}
consteval bool sized(info obj) {
    try { size_of(obj); }
    catch (std::meta::exception&) { return false; }
    return true;
}
static_assert(aligned(^^storage) && !sized(^^storage));
static_assert(!aligned(^^Natural::flags));
static_assert(!aligned(^^long[]));
static_assert(aligned(^^char&));
int main() {}
EOF
for compiler in "$c" ${REFLECTION_CXX:+"$REFLECTION_CXX"}; do
    "$compiler" -std=c++26 -freflection -O3 -Werror layout.cpp -o run
    ./run
done
echo 'reflection alignment tests passed'
