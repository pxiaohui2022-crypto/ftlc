#!/bin/sh
# Check non-dependent reflection arrays before a generic lambda is invoked.
set -eu
c=$(realpath "$1")
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
cd "$d"
cat >ok.cpp <<'EOF'
#include <meta>
using namespace std::meta;
template<class T> consteval int measure() {
    auto fn = []<int K>(auto) {
        constexpr info table[] = {^^T, ^^long};
        using Selected = [:table[K]:];
        constexpr info more[] = {^^T};
        using Pick = [:false ? more[4] : more[0]:];
        {
            constexpr info more[3] = {^^short, ^^long, ^^double};
            using Local = [:more[2]:];
            static_assert(sizeof(Local) == sizeof(double));
        }
        return sizeof(Selected) + sizeof(Pick);
    };
    return fn.template operator()<1>(0);
}
static_assert(measure<int>() == sizeof(long) + sizeof(int));
int main() { return measure<char>() != sizeof(long) + 1; }
EOF
cat >bad.txt <<'EOF'
constexpr info a[1] = {^^T}; using R = [:a[-1]:];
constexpr info a[] = {^^int, ^^T}; using R = [:a[2]:];
constexpr info a[2] = {^^T}; using R = [:a[1]:];
constexpr info a[1 + 1] = {^^int, ^^T}; using R = [:a[2 + 1]:];
EOF
for compiler in "$c" ${REFLECTION_CXX:+"$REFLECTION_CXX"}; do
    for opt in -O0 -O3; do
        "$compiler" -std=c++26 -freflection "$opt" -Werror ok.cpp -o ok
        ./ok
        if [ "$compiler" = "$c" ]; then
            "$compiler" --native-link -std=c++26 -freflection "$opt" -Werror ok.cpp -o native
            ./native
        fi
    done
    while IFS= read -r source; do
        cat >bad.cpp <<EOF
#include <meta>
using namespace std::meta;
template<class T> consteval int measure() {
    auto unused = [](this auto) {
        $source
    };
    return 9;
}
static_assert(measure<int>() == 9);
EOF
        if "$compiler" -std=c++26 -freflection -fsyntax-only bad.cpp >err 2>&1; then
            echo "unexpected acceptance by $compiler: $source" >&2
            exit 1
        fi
        grep -q 'bad.cpp:5:.*error:' err && ! grep -q 'internal compiler error' err || { cat err >&2; exit 1; }
    done <bad.txt
done
echo 'C++26 generic lambda splice bounds tests passed'
