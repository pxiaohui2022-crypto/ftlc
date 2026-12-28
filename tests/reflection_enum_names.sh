#!/bin/sh
set -eu
c=$(realpath "$(command -v "$1")")
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
cd "$d"

cat >names.cpp <<'EOF'
#include <meta>
using namespace std::meta;
enum class Open {
    first, second = is_enumerable_type(^^Open) ? 42 : has_parent(^^first)
};
static_assert(int(Open::second) == 1);
static_assert(is_enumerable_type(^^Open));
enum Unfixed { item = is_complete_type(^^Unfixed) ? 42 : 7 };
static_assert(item == 7 && is_complete_type(^^Unfixed));

typedef enum { alpha, beta = has_identifier(parent_of(^^alpha)) ? 0 : 1 } *P, Code, Other;
static_assert(beta == 1);
static_assert(identifier_of(parent_of(^^alpha)) == "Code");
static_assert(identifier_of(dealias(^^Other)) == "Code");
static_assert(has_external_linkage(parent_of(^^alpha)));
typedef struct {
    int field;
    static_assert(!has_identifier(parent_of(^^field)));
} Record, Copy;
static_assert(identifier_of(parent_of(^^Record::field)) == "Record");
static_assert(identifier_of(dealias(^^Copy)) == "Record");
enum { unnamed };
typedef decltype(unnamed) Later;
static_assert(!has_identifier(dealias(^^Later)));
namespace {
    int hidden;
    static_assert(!has_identifier(parent_of(^^hidden)));
}
int operator""_unit(const char*);
static_assert(identifier_of(^^operator""_unit) == "_unit");
template<class... T> void inspect(int count, T... args) {}
static_assert(has_identifier(parameters_of(^^inspect<int, long>)[0]));
static_assert(!has_identifier(parameters_of(^^inspect<int, long>)[2]));
void check() {
    __extension__ constexpr bool named = has_identifier(({ struct Local {}; ^^Local; }));
    static_assert(named);
}
EOF
for compiler in "$c" ${REFLECTION_CXX:+"$REFLECTION_CXX"}; do
    "$compiler" -std=c++26 -freflection -c names.cpp -o names.o
    for invalid in 'enum class E { a, b = enumerators_of(^^E).size() };' \
        'void f(){ ({ ^^int; }); }' 'void f(){ auto v = ({ ^^int; }); }'; do
        printf '#include <meta>\nusing namespace std::meta;\n%s\n' "$invalid" >bad.cpp
        if "$compiler" -std=c++26 -freflection -c bad.cpp -o bad.o >bad.log 2>&1; then
            echo "$compiler accepted $invalid" >&2
            exit 1
        fi
        grep -q 'error:' bad.log || { cat bad.log >&2; exit 1; }
    done
done
