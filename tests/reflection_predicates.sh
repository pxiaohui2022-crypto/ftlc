#!/bin/sh
set -eu
c=$(realpath "$(command -v "$1")")
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
cd "$d"

cat >queries.cpp <<'EOF'
#include <meta>
#include <ranges>
#include <vector>
#include <type_traits>
using namespace std::meta;

struct Record {
    int id;
    double value;
    void clear();
};
enum class Band { low, high };
[[=41, =7]] void tagged();
namespace operators_test {
template<class T> bool operator==(Record, T);
}

constexpr info none;
constexpr info candidates[] = {^^double, ^^short, ^^int};
consteval bool check(bool (*pred)(info)) {
    info local;
    return local == none && !pred(local) && pred(^^Record);
}
static_assert(check(&is_type));
static_assert(check(is_type));
static_assert(std::is_same_v<decltype(is_type), bool(info)>);
static_assert(is_operator_function(^^operators_test::operator==<int>));
static_assert(is_operator_function_template(^^operators_test::operator==));
static_assert((candidates | std::views::filter(is_integral_type)).front() == ^^short);
static_assert((candidates | std::views::transform(size_of)).front() == sizeof(double));
static_assert((annotations_of(^^tagged) | std::views::transform(constant_of) |
               std::ranges::to<std::vector>()) == std::vector{reflect_constant(41), reflect_constant(7)});
static_assert((members_of(^^Record, access_context::current()) |
               std::views::filter(is_nonstatic_data_member)).front() == ^^Record::id);
static_assert((candidates | std::views::filter([](info m) { return is_integral_type(m); }) |
               std::ranges::to<std::vector>()).size() == 2);

template<class Name, class Offset, class Fields, class Enum>
consteval bool describe(Name name, Offset offset, Fields fields, Enum values) {
    auto v = fields(^^Record, access_context::current());
    return v.size() == 2 && name(v[1]) == "value" && offset(v[0]).bytes == 0
        && values(^^Band).size() == 2;
}
static_assert(describe(identifier_of, offset_of, nonstatic_data_members_of, enumerators_of));

template<class Measure>
consteval unsigned measure(Measure fn, info what) {
    try { return fn(what); }
    catch (const exception& e) { return e.from() == ^^size_of ? 91 : 0; }
}
static_assert(measure(size_of, ^^void) == 91);
int main() {
    return measure(size_of, ^^int) != sizeof(int);
}
EOF

for compiler in "$c" ${REFLECTION_CXX:+"$REFLECTION_CXX"}; do
    for opt in -O0 -O3; do
        "$compiler" -std=c++26 -freflection "$opt" -Werror queries.cpp -o run
        ./run
    done
done
"$c" --native-object -std=c++26 -freflection -O3 -Werror -c queries.cpp -o queries.o
"${CXX:-c++}" queries.o -o native
./native

reject() {
    cat >bad.cpp <<EOF
#include <meta>
#include <ranges>
using namespace std::meta;
$1
EOF
    for compiler in "$c" ${REFLECTION_CXX:+"$REFLECTION_CXX"}; do
        if "$compiler" -std=c++26 -freflection -c bad.cpp -o bad.o >bad.log 2>&1; then
            echo "unexpectedly accepted by $compiler: $1" >&2
            exit 1
        fi
        grep -q 'error:' bad.log || { cat bad.log >&2; exit 1; }
    done
}
reject 'constexpr auto ptr = &is_type;'
reject 'consteval int wrong(info x) { return static_cast<int&>(x); }'
reject 'consteval auto get() { return &is_type; } constexpr auto ptr = get();'
reject 'constexpr info seq[] = {^^int}; constexpr auto view = seq | std::views::filter(is_type);'
reject 'consteval bool f(bool (*p)(info)) { return p(^^int); } static_assert(f(size_of));'
reject 'constexpr info seq[] = {^^void}; static_assert((seq | std::views::transform(size_of)).front() > 0);'
reject 'constexpr info seq[] = {^^int}; static_assert((seq | std::views::filter(is_type)).empty());'
