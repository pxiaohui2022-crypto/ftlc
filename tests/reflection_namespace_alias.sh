#!/bin/sh
set -eu
c=$(realpath "$(command -v "$1")")
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
cd "$d"
cat >qualified.cpp <<'EOF'
#include <meta>
namespace first {
    template<int I> struct Row { static constexpr int size = I + 2; int x; };
    namespace nested { constexpr int value = 31; }
    constexpr int value = 7;
}
namespace second { constexpr int value = 4; }
template<int I> struct Row { static constexpr int size = 99; };
namespace one = [:^^first:];
namespace two = [:^^one:]::nested;
namespace three = [:^^:: :]::second;
namespace standard = [:^^std:];
static_assert(standard::meta::is_namespace_alias(^^one));
static_assert(std::meta::dealias(^^two) == ^^first::nested);
static_assert(two::value == 31 && three::value == 4);
static_assert([:^^first:]::Row<2>::size == 4);
template<std::meta::info N> constexpr int read() {
    namespace local = [:N:];
    return local::value;
}
template<std::meta::info N> constexpr int width() {
    return [:N:]::template Row<8>::size;
}
static_assert(read<^^first>() == 7 && read<^^second>() == 4 && width<^^first>() == 10);
int main() {
    namespace chosen = [:^^one:];
    chosen::Row<3> r{6};
    return r.x != 6 || Row<4>::size != 99;
}
EOF
for compiler in "$c" ${REFLECTION_CXX:+"$REFLECTION_CXX"}; do
    for opt in -O0 -O3; do
        "$compiler" -std=c++26 -freflection -Werror "$opt" qualified.cpp -o app
        ./app
        if [ "$compiler" = "$c" ]; then
            "$compiler" --native-link -std=c++26 -freflection -Werror "$opt" qualified.cpp -o native
            ./native
        fi
    done
    reject() {
        printf '%s\n' '#include <meta>' 'namespace ns { int data; struct S {}; }' "namespace N = $1;" >bad.cpp
        if "$compiler" -std=c++26 -freflection -fsyntax-only bad.cpp >err 2>&1; then
            echo "accepted invalid namespace alias $1" >&2
            exit 1
        fi
        grep -q 'bad.cpp:3:.*error:' err && ! grep -q 'internal compiler error' err || { cat err >&2; exit 1; }
    }
    reject '[:^^ns:]::data'
    reject '[:^^ns:]::absent'
    reject '::[:^^ns:]'
    if [ "$compiler" = "$c" ]; then
        # [namespace.alias] excludes the global namespace and non-namespaces.
        # GCC 16 accepts the first and can crash on the others.
        reject '[:^^:: :]'
        reject '[:^^ns::S:]'
        reject '[:^^int:]'
        reject '[:^^ns::data:]'
    fi
done
echo 'C++26 namespace alias and qualified splice tests passed'
