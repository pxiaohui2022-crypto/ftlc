#!/bin/sh
set -eu
c=$(realpath "$(command -v "$1")")
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
cd "$d"

cat >instances.cpp <<'EOF'
#include <meta>
using namespace std::meta;
typedef long Size [[=2, =3]];
static_assert(annotations_of(^^Size).size() == 2);
static_assert(annotations_of(dealias(^^Size)).empty());
template<int N> struct Tags {
    using Key [[=N]] = int;
    typedef int Value [[=N+1]];
};
static_assert(extract<int>(annotations_of(^^Tags<8>::Key)[0]) == 8);
static_assert(extract<int>(annotations_of(^^Tags<9>::Key)[0]) == 9);
static_assert(extract<int>(annotations_of(^^Tags<8>::Value)[0]) == 9);
static_assert(extract<int>(annotations_of(^^Tags<9>::Value)[0]) == 10);

extern int value;
consteval int count() { return annotations_of_with_type(^^value, ^^int).size(); }
static_assert(count() == 0);
[[=13, =14L]] extern int value;
static_assert(count() == 1);
[[=5]] int value;
static_assert(count() == 2);

template<int N> int number [[=N+1, =7]];
static_assert(extract<int>(annotations_of(^^number<2>)[0]) == 3);
static_assert(annotations_of(^^number<2>)[1] != annotations_of(^^number<3>)[1]);
static_assert(annotations_of(^^number<3>) == annotations_of(^^number<3>));
template<class T> constexpr int id [[=1]] = 0;
template<class T> constexpr int id<T*> [[=2]] = 0;
static_assert(extract<int>(annotations_of(^^id<int*>)[0]) == 2);
struct A {};
struct B {};
template<class... T> struct Mix : [[=17]] T... {};
constexpr auto ctx = access_context::current();
static_assert(extract<int>(annotations_of(bases_of(^^Mix<A,B>, ctx)[1])[0]) == 17);
template<int... I> consteval info annotated() {
    [[=99, =(I+3)..., =100]] int entry;
    return ^^entry;
}
static_assert(annotations_of(annotated<>()).size() == 2);
static_assert(annotations_of(annotated<1,2>()).size() == 4);
static_assert(extract<int>(annotations_of(annotated<1,2>())[2]) == 5);
EOF
cat >bad.cpp <<'EOF'
#include <meta>
template<int... I> consteval auto invalid() {
    [[=(7)...]] int v;
    return ^^v;
}
constexpr auto v = invalid<1>();
EOF
for compiler in "$c" ${REFLECTION_CXX:+"$REFLECTION_CXX"}; do
    "$compiler" -std=c++26 -freflection -c instances.cpp -o instances.o
    if "$compiler" -std=c++26 -freflection -c bad.cpp -o bad.o >bad.log 2>&1; then
        echo "$compiler accepted an annotation expansion without a pack" >&2
        exit 1
    fi
    grep -q 'error:' bad.log || { cat bad.log >&2; exit 1; }
done
