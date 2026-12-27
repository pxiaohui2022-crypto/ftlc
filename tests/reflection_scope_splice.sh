#!/bin/sh
# Qualified lookup after class, enum, template and namespace scope splices.
set -eu
ulimit -c 0
c=$(realpath "$1")
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
cd "$d"
cat >defs.hpp <<'EOF'
#include <meta>
#include <type_traits>
namespace api {
    constexpr int count = 7;
    constexpr int add(int x, int y) { return x+y; }
    constexpr double add(double x, double y) { return x-y; }
    namespace nested { constexpr int value = 13; }
    struct Leaf { static constexpr int id = 11; };
}
struct Box {
    int value;
    static constexpr int count = 4;
    static constexpr int add(int x) { return x+count; }
    constexpr int get() const { return value; }
    struct Leaf { static constexpr int id = 9; };
    using type = long;
};
enum class Mode { fast, slow };
template<int I> struct Store { static constexpr int count = I; using type = short; int value; };
template<int I> using Alias = Store<I>;
constexpr auto box = ^^Box;
constexpr auto outer = ^^box;
constexpr int value = 17;
EOF
cat >test.cpp <<'EOF'
#include "defs.hpp"
static_assert([:box:]::count == 4);
static_assert([:^^Box:]::add(2) == 6);
static_assert([:[:outer:]:]::Leaf::id == 9);
static_assert([:^^Mode:]::slow == Mode::slow);
static_assert([:^^api:]::add(2,3) == 5);
static_assert([:^^api:]::nested::value == 13);
static_assert([:^^api:]::Leaf::id == 11);
static_assert(template [:^^Alias:]<3>::count == 3);
static_assert([:^^Store<8>:]::count == 8);
using A = [:box:];
using B = typename [:[:outer:]:]::type;
using C = typename [:^^api:]::Leaf;
using D = typename template [:^^Store:]<3>::type;
using F = [:^^Alias:]<5>;
static_assert(std::is_same_v<A,Box> && std::is_same_v<B,long>);
static_assert(std::is_same_v<C,api::Leaf> && std::is_same_v<D,short> && F::count == 5);
template<std::meta::info M> using member_type = typename [:M:]::type;
static_assert(std::is_same_v<member_type<^^Box>,long>);
template<class... Ts> constexpr int sum() {
    int n = 0;
    template for (constexpr auto i : {0,1}) { n += [:^^Ts...[i]:]::count; }
    return n;
}
static_assert(sum<Box,Store<7>>() == 11);
template [:^^Store:]<4>::type global = 2;
auto size() -> [:^^short:] { return global; }
int main() {
    int count = 1, value = 3;
    if ([:^^api:]::count != 7 || count != 1 || [:^^:: :]::value != 17 || value != 3) return 1;
    [:box:]::type x = 4;
    template [:^^Store:]<2>::type y = 5;
    if (x+y != 9 || size() != 2) return 2;
    Box b{6};
    auto field = &[:box:]::value;
    ++(b.*field);
    if (b.get() != 7) return 3;
    Store<1> s{4};
    auto member = &template [:^^Store:]<1>::value;
    if (s.*member != 4) return 4;
    using enum [:^^Mode:];
    return fast != Mode::fast || static_cast<[:^^short:]>(7) != 7;
}
EOF
# The native backend has a separate indirect member function call path.
# Exercise pointer formation and invocation with the standalone linker.
cat >call.cpp <<'EOF'
#include "defs.hpp"
int main() {
    Box b{7};
    auto get = &[:box:]::get;
    return (b.*get)() != 7;
}
EOF
cat >bad.txt <<'EOF'
static_assert([:^^Store:]<3>::count == 3);
static_assert([:^^int:]::missing == 0);
static_assert([:box:]::value == 3);
class Hidden { static constexpr int count=4; }; static_assert([:^^Hidden:]::count == 4);
using Bad = typename [:box:]::count;
using Bad = typename [:^^Box::add:];
using Bad = typename [:^^api:]::Box;
int f(){return [:^^api:]::value;}
int f(){[:box:] b{};return b.value;}
struct Bits { int b:2; }; auto p = &[:^^Bits:]::b;
struct Ref { int& r; }; auto p = &[:^^Ref:]::r;
EOF
for compiler in "$c" ${REFLECTION_CXX:+"$REFLECTION_CXX"}; do
    for opt in -O0 -O3; do
        "$compiler" -std=c++26 -freflection "$opt" -Werror test.cpp -o run
        ./run
        "$compiler" -std=c++26 -freflection "$opt" -Werror call.cpp -o call
        ./call
        if [ "$compiler" = "$c" ]; then
            "$compiler" --native-link -std=c++26 -freflection "$opt" -Werror test.cpp -o native
            ./native
        fi
    done
    while IFS= read -r line; do
        printf '%s\n' '#include "defs.hpp"' "$line" >bad.cpp
        if "$compiler" -std=c++26 -freflection -fsyntax-only bad.cpp >err 2>&1; then
            echo "unexpected acceptance by $compiler: $line" >&2
            exit 1
        fi
        grep -q 'error:' err || { cat err >&2; exit 1; }
    done <bad.txt
done
echo 'C++26 reflection scope splice tests passed'
