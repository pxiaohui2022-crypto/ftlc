#!/bin/sh
set -eu
c=$(realpath "$1")
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
cd "$d"

cat >queries.cpp <<'EOF'
#include <meta>
namespace sample::nested {
    struct Record { char tag; double weight; };
    enum class Code { low = -2, high = 9 };
    using Alias = Record;
}
struct Empty {};

consteval bool within(std::meta::info type, std::meta::info owner) {
    for (auto scope = std::meta::parent_of(type); scope != ^^::; scope = std::meta::parent_of(scope))
        if (scope == owner) return true;
    return false;
}
consteval bool check(std::meta::info type, unsigned index) {
    auto fields = std::meta::nonstatic_data_members_of(type, std::meta::access_context::unchecked());
    if (index >= fields.size()) return false;
    auto f = fields[index];
    return std::meta::is_nonstatic_data_member(f) && std::meta::parent_of(f) == type
        && std::meta::identifier_of(f) == "weight" && std::meta::type_of(f) == (^^double)
        && std::meta::offset_of(f).bytes == 8;
}
consteval auto extract(std::meta::info e) { return std::meta::extract<sample::nested::Code>(e); }
constexpr auto record = ^^sample::nested::Record;
static_assert(std::meta::parent_of(^^sample::nested::Record::weight) == record);
static_assert(std::meta::parent_of(^^sample::nested::Alias) == ^^sample::nested);
static_assert(std::meta::is_namespace(^^sample));
static_assert(std::meta::identifier_of(^^sample::nested) == "nested");
static_assert(std::meta::parent_of(^^sample) == ^^::);
static_assert(!std::meta::has_parent(^^::));
static_assert(within(record, ^^sample));
static_assert(within(^^sample::nested::Code, ^^sample));
static_assert(!within(record, ^^std));
static_assert(within(^^std::string_view, ^^std));
static_assert(!within(^^Empty, ^^sample));
static_assert(check(record, 1));
static_assert(!check(record, 0));
static_assert(!check(^^Empty, 0));
static_assert(extract(^^sample::nested::Code::low) == sample::nested::Code::low);
int main() { return !check(record, 1); }
EOF
cat >bad.cpp <<'EOF'
#include <meta>
consteval auto parent(std::meta::info x) { return std::meta::parent_of(x); }
constexpr auto invalid = parent(^^::);
EOF
for compiler in "$c" ${REFLECTION_CXX:+"$REFLECTION_CXX"}; do
    "$compiler" -std=c++26 -freflection -O3 -Werror queries.cpp -o run
    ./run
    if "$compiler" -std=c++26 -freflection -fsyntax-only bad.cpp >err 2>&1; then
        echo "accepted parent_of the global namespace" >&2
        exit 1
    fi
    grep -q 'error:' err || { cat err >&2; exit 1; }
done
echo 'consteval reflection tests passed'
