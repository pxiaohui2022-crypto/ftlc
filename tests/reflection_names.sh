#!/bin/sh
set -eu
c=$(realpath "$(command -v "$1")")
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
cd "$d"
run() {
    cat >ok.cpp
    for compiler in "$c" ${REFLECTION_CXX:+"$REFLECTION_CXX"}; do
        "$compiler" -std=c++26 -freflection -O3 -Werror ok.cpp -o run
        ./run
    done
}

run <<'EOF'
#include <meta>
#include <string_view>
namespace n {
struct Base {int x;};
struct Child : Base { int price; int 速度; };
using Alias = Child;
template<class T> using Ptr = T*;
template<class T> concept Positive = sizeof(T)>0;
enum class Mode {ready};
}
constexpr auto base=std::meta::bases_of(^^n::Child,std::meta::access_context::unchecked())[0];
static_assert(std::meta::has_identifier(base));
static_assert(std::meta::identifier_of(base)=="Base");
static_assert(std::meta::u8identifier_of(^^n::Child::速度)==u8"速度");
static_assert(std::meta::identifier_of(^^n::Child::速度)=="速度");
static_assert(std::meta::display_string_of(^^n::Child::price)=="n::Child::price");
static_assert(std::meta::u8display_string_of(^^n::Child::速度)==u8"n::Child::速度");
static_assert(!std::meta::has_identifier(^^const n::Child));
static_assert(!std::meta::has_identifier(^^volatile n::Mode));
static_assert(!std::meta::has_identifier(^^n::Ptr<int>));
static_assert(std::meta::has_identifier(^^n::Alias));
static_assert(std::meta::identifier_of(^^n::Positive)=="Positive");
consteval bool text(std::meta::info m){
 return std::meta::u8identifier_of(m)==u8"速度" && std::meta::display_string_of(m)=="n::Child::速度";
}
static_assert(text(^^n::Child::速度));
int main(){}
EOF

run <<'EOF'
#include <meta>
namespace api {
template<class T> concept Scalar = sizeof(T) <= 8;
}
static_assert(std::meta::is_concept(^^api::Scalar));
static_assert(std::meta::is_template(^^api::Scalar));
static_assert(std::meta::has_identifier(^^api::Scalar));
static_assert(std::meta::identifier_of(^^api::Scalar)=="Scalar");
static_assert(std::meta::parent_of(^^api::Scalar)==^^api);
int main(){}
EOF

# Display spelling is implementation-defined. These examples exercise the
# GNU-style names emitted by FTLC, including the type of a function parameter.
run <<'EOF'
#include <meta>
namespace sample {
struct Point { int value; int add(int n) const {return n+value;} };
enum class Kind {on};
template<class T> struct Box {};
}
static_assert(std::meta::display_string_of(^^sample::Point::add)=="int sample::Point::add(int) const");
static_assert(std::meta::display_string_of(std::meta::parameters_of(^^sample::Point::add)[0])==
              "<parameter n of int sample::Point::add(int) const>");
static_assert(std::meta::u8display_string_of(^^sample::Kind::on)==u8"sample::Kind::on");
static_assert(std::meta::display_string_of(^^sample::Box<int>)=="sample::Box<int>");
static_assert(std::meta::display_string_of(std::meta::info{})=="<null reflection>");
static_assert(std::meta::display_string_of(std::meta::reflect_constant(42))=="42");
int main(){}
EOF

run <<'EOF'
#include <meta>
#include <string_view>
#line 100 "inputs/model.hpp"
namespace feature {
struct A { int i; };
int f(int value) {return value;}
using Alias=A;
enum class E { x, y };
}
namespace feat=feature;
constexpr auto site=std::meta::source_location_of(^^feature::A::i);
static_assert(site.line()==101 && site.column()==16);
static_assert(std::string_view(site.file_name())=="inputs/model.hpp");
static_assert(std::meta::source_location_of(^^feature).line()==100);
static_assert(std::meta::source_location_of(^^feature::A).line()==101);
static_assert(std::meta::source_location_of(^^feature::f).line()==102);
static_assert(std::meta::source_location_of(std::meta::parameters_of(^^feature::f)[0]).column()==11);
static_assert(std::meta::source_location_of(^^feature::Alias).line()==103);
static_assert(std::meta::source_location_of(^^feature::E::y).line()==104);
static_assert(std::meta::source_location_of(^^feat).line()==106);
static_assert(std::meta::source_location_of(^^int).line()==0);
static_assert(std::meta::source_location_of(^^::).column()==0);
static_assert(std::meta::source_location_of(std::meta::info{}).line()==0);
consteval unsigned line(std::meta::info x) {return std::meta::source_location_of(x).line();}
static_assert(line(^^feature::A::i)==101);
int main(){return site.line()!=101;}
EOF

run <<'EOF'
#include <meta>
using namespace std::meta;
namespace { namespace internal {} }
void work(int, long index);
struct Base {};
struct Record : [[=2]] Base {};
constexpr auto base = bases_of(^^Record, access_context::current())[0];
static_assert(display_string_of(base) == "Record: Base");
static_assert(display_string_of(^^internal) == "{anonymous}::internal");
static_assert(display_string_of(parameters_of(^^work)[0]) == "<unnamed parameter 1 of void work(int, long int)>");
static_assert(source_location_of(annotations_of(base)[0]).line() == source_location_of(^^Record).line());
enum Status {good};
static_assert(u8display_string_of(^^good) == u8"good");
int table[2][3];
static_assert(display_string_of(reflect_object(table[1][0])) == "table[1][0]");
static_assert(display_string_of(data_member_spec(^^int, {.name="id", .alignment=32, .no_unique_address=true}))
              == "(int, id, 32, , true, {})");
#line 200 "source.hpp"
[[=7]]
[[=7]] int y;
static_assert(source_location_of(annotations_of(^^y)[0]).line() == 200);
static_assert(source_location_of(annotations_of(^^y)[1]).line() == 201);
int main(){}
EOF

run <<'EOF'
#include <meta>
using namespace std::meta;
namespace api { namespace lib = ::std; }
namespace alias = api::lib;
static_assert(^^alias != ^^std);
static_assert(^^alias != ^^api::lib);
static_assert(dealias(^^alias) == ^^std);
static_assert(identifier_of(^^alias) == "alias");
static_assert(parent_of(^^api::lib) == ^^api);
static_assert(api::lib::meta::is_namespace_alias(^^api::lib));
static_assert(members_of(^^api, access_context::current())[0] == ^^api::lib);
void local() {
    namespace scope = ::std;
    constexpr auto first = ^^scope;
    namespace scope = ::std;
    static_assert(first == ^^scope);
    static_assert(!has_linkage(first) && !is_namespace_member(first));
    static_assert(parent_of(first) == ^^local);
    {
        namespace scope = api;
        static_assert(^^scope != first);
        static_assert(dealias(^^scope) == ^^api);
    }
    static_assert(^^scope == first);
}
int main() { local(); }
EOF

reject() {
    printf '%s\n' '#include <meta>' 'constexpr auto u = std::meta::access_context::unchecked();' "$1" >bad.cpp
    for compiler in "$c" ${REFLECTION_CXX:+"$REFLECTION_CXX"}; do
        if "$compiler" -std=c++26 -freflection -fsyntax-only bad.cpp >err 2>&1; then
            echo "unexpected acceptance by $compiler: $1" >&2
            exit 1
        fi
        grep -q 'error:' err || { cat err >&2; exit 1; }
    done
}

reject 'constexpr auto x=std::meta::u8identifier_of(^^int);'
reject 'namespace n{} namespace lib=std; namespace lib=n;'
reject 'namespace a{} namespace b{} void f(){namespace same=a; namespace same=b;}'
reject 'struct X{}; constexpr auto x=std::meta::identifier_of(^^const X);'
reject 'namespace a{template<class T> concept C=true;} namespace b{} constexpr auto r=^^b::C;'
echo 'reflection name tests passed'
