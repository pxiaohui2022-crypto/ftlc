#!/bin/sh
set -eu
c=$(realpath "$(command -v "$1")")
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
cd "$d"
export LC_ALL=C
cat > array.cpp <<'EOF'
#include <array>
#include <stdexcept>
#include <tuple>
#include <type_traits>
struct alignas(64) Token {
    Token() = delete;
    Token(const Token&) = delete;
    Token& operator=(const Token&) = delete;
    ~Token() {}
};
using Empty = std::array<Token, 0>;
using One = std::array<Token, 1>;
static_assert(sizeof(Empty) == 1 && alignof(Empty) == 1);
static_assert(std::tuple_size_v<Empty> == 0 && std::tuple_size_v<One> == 1);
static_assert(std::is_copy_constructible_v<Empty> && std::is_copy_assignable_v<Empty>);
static_assert(std::is_trivially_destructible_v<Empty>);
static_assert(!std::is_copy_constructible_v<One> && !std::is_copy_assignable_v<One>);
static_assert(!std::is_trivially_destructible_v<One> && alignof(One) == 64);
static_assert(!std::is_copy_assignable_v<std::array<const int, 1>>);
static_assert(std::is_copy_assignable_v<std::array<const int, 0>>);

int main() {
    Empty a{};
    auto b = a;
    b = a;
    const Empty& c = b;
    if (!c.empty() || c.size() || c.begin() != c.end() || c.data() != c.begin()) return 1;
    if (a.rbegin() != a.rend() || c.crbegin() != c.crend() || c.cbegin() != c.cend()) return 2;
    try { (void)c.at(0); return 3; } catch (const std::out_of_range&) {}
    std::array<int, 3> nums{2, 4, 6};
    auto& [x, y, z] = nums;
    y += 3;
    if (x != 2 || z != 6 || nums.at(1) != 7 || std::get<1>(nums) != 7) return 4;
    if (nums.front() != 2 || nums.back() != 6 || *nums.rbegin() != 6) return 5;
    nums.fill(9);
    for (int i : nums) if (i != 9) return 6;
}
EOF
for opt in -O0 -O3; do
    "$c" -std=c++26 "$opt" array.cpp -o test_array
    ./test_array
done
cat > bad.cpp <<'EOF'
#include <array>
void f() { auto [one] = std::array<int, 0>{}; }
EOF
if "$c" -std=c++26 -fsyntax-only bad.cpp 2>err; then exit 1; fi
grep -q 'structured binding' err || { cat err >&2; exit 1; }
echo 'zero-size array tests passed'
