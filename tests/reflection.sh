#!/bin/sh
set -eu
c=$(realpath "$1")
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
cd "$d"

cat >reflect.cpp <<'EOF'
#include <meta>
#include <type_traits>
struct Base { int id; };
struct Record : Base {
    char tag;
    static int skip;
    double weight;
    unsigned first : 10;
    unsigned second : 7;
    const int limit;
private:
    int hidden;
};
struct Empty {};
struct Point { int x; int y; };
using Alias = Point;
enum class Code : int { negative = -2, positive = 3, same = 3 };

template<class T> consteval auto count() {
    return std::meta::nonstatic_data_members_of(^^T, std::meta::access_context::unchecked()).size();
}
constexpr std::meta::access_context access = std::meta::access_context::unchecked();
constexpr std::meta::info record = ^^Record;
constexpr auto fields = std::define_static_array(std::meta::nonstatic_data_members_of(record, access));
constexpr auto bases = std::define_static_array(std::meta::bases_of(record, access));
constexpr auto values = std::define_static_array(std::meta::enumerators_of(^^Code));
static_assert(count<Empty>() == 0);
static_assert(count<Record>() == 6);
static_assert(std::meta::nonstatic_data_members_of(record, std::meta::access_context::unprivileged()).size() == 5);
static_assert(std::meta::nonstatic_data_members_of(record, std::meta::access_context::current()).size() == 5);
static_assert(bases.size() == 1 && std::meta::is_base(bases[0]));
static_assert(std::meta::type_of(bases[0]) == ^^Base);
static_assert(std::meta::offset_of(bases[0]).bytes == 0);
static_assert(fields.size() == 6 && fields[0] == ^^Record::tag);
static_assert(std::meta::parent_of(fields[1]) == record);
static_assert(std::meta::is_nonstatic_data_member(fields[1]));
static_assert(std::meta::identifier_of(fields[1]) == "weight");
static_assert(std::meta::identifier_of(fields[5]) == "hidden");
static_assert(std::meta::type_of(fields[1]) == ^^double);
static_assert(std::meta::type_of(fields[4]) == ^^const int);
using Weight = typename [:std::meta::type_of(fields[1]):];
static_assert(std::is_same_v<Weight, double>);
static_assert(std::meta::size_of(record) == sizeof(Record));
static_assert(std::meta::alignment_of(record) == alignof(Record));
static_assert(std::meta::bit_size_of(fields[2]) == 10);
static_assert(std::meta::is_bit_field(fields[3]));
constexpr std::meta::member_offset first = std::meta::offset_of(fields[2]);
constexpr auto second = std::meta::offset_of(fields[3]);
static_assert(second.total_bits() == first.total_bits() + 10);
static_assert(second.bytes == first.bytes + 1 && second.bits == 2);
static_assert(std::meta::is_type_alias(^^Alias) && ^^Alias != ^^Point);
static_assert(std::meta::dealias(^^Alias) == ^^Point);
static_assert(std::meta::identifier_of(^^Alias) == "Alias");
static_assert(values.size() == 3 && values[1] != values[2]);
static_assert(std::meta::is_enumerator(values[1]));
static_assert(std::meta::type_of(values[1]) == ^^Code);
static_assert(std::meta::identifier_of(values[1]) == "positive");
static_assert(std::meta::extract<Code>(values[0]) == Code::negative);
static_assert([:values[2]:] == Code::positive);
constexpr auto y = ^^Point::y;
static_assert(Point{7, 9}.[:y:] == 9);
constexpr int enum_digits() {
    int n = 0;
    template for (constexpr auto e : values) {
        static_assert(std::meta::type_of(e) == ^^Code);
        n = n * 10 + int(std::meta::extract<Code>(e));
    }
    return n;
}
static_assert(enum_digits() == -167);
constexpr int field_sizes() {
    int n = 0;
    template for (constexpr auto m : fields) {
        using T = typename [:std::meta::type_of(m):];
        n += sizeof(T);
    }
    return n;
}
static_assert(field_sizes() == sizeof(char) + sizeof(double) + 4*sizeof(int));
int main(int argc, char**) {
    Point p{argc, 2};
    p.[:y:] += 40;
    template for (constexpr auto m : std::define_static_array(std::meta::nonstatic_data_members_of(^^Point, access)))
        p.[:m:] += 2;
    return p.x != argc+2 || p.y != 44 || std::meta::offset_of(y).bytes != sizeof(int) || enum_digits() != -167;
}
EOF

positive() {
    compiler=$1
    shift
    "$compiler" "$@" -std=c++26 -freflection -Werror reflect.cpp -o run
    ./run
}
for opt in -O0 -O3; do
    positive "$c" "$opt"
    positive "$c" --native-link "$opt"
done
if [ -n "${REFLECTION_CXX:-}" ]; then positive "$REFLECTION_CXX" -O2; fi

# Source-bearing FTLC objects are parsed again at link time.
"$c" -std=c++26 -freflection -Werror -c reflect.cpp -o reflect.o
"$c" -Werror reflect.o -o linked
./linked

reject() {
    printf '%s\n' '#include <meta>' 'struct S { int x; };' "$1" >bad.cpp
    for compiler in "$c" ${REFLECTION_CXX:+"$REFLECTION_CXX"}; do
        if "$compiler" -std=c++26 -freflection -fsyntax-only bad.cpp >err 2>&1; then
            echo "unexpected acceptance by $compiler: $1" >&2
            exit 1
        fi
        grep -q 'error:' err || { cat err >&2; exit 1; }
    done
}
reject 'static_assert(std::meta::enumerators_of(^^S).size() == 0);'
reject 'static_assert(std::meta::identifier_of(^^S::x) == "wrong");'
reject 'static_assert(std::meta::offset_of(^^S::x).bytes == 1);'
reject 'struct Incomplete; constexpr auto n = std::meta::nonstatic_data_members_of(^^Incomplete, std::meta::access_context::unchecked()).size();'
reject 'enum class E { a }; constexpr auto x = std::meta::extract<int>(^^E::a);'
reject 'constexpr auto m = std::meta::enumerators_of(^^int);'
reject 'constexpr auto m = std::meta::type_of(1);'
reject 'constexpr auto m = static_cast<std::meta::info>(1);'
reject 'class C { int x; }; constexpr auto m = ^^C::x;'
reject 'using Bad = typename [:^^S::x:];'
reject 'enum class E { a }; constexpr auto m = std::meta::enumerators_of(^^E)[1];'
reject 'struct T { int x; }; int f(T a) { return a.[:^^S::x:]; }'
reject 'enum class E { a, b }; void f() { template for (constexpr auto e : std::define_static_array(std::meta::enumerators_of(^^E))) static_assert(e != ^^E::b); }'
echo 'static reflection tests passed'
