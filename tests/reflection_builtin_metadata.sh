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
static_assert(std::meta::is_namespace(^^std::meta));
static_assert(std::meta::parent_of(^^std::meta)==^^std);
static_assert(std::meta::parent_of(^^std::meta::info)==^^std::meta);
static_assert(std::meta::identifier_of(^^std::meta)=="meta");
static_assert(std::meta::is_type_alias(^^std::meta::info));
static_assert(std::meta::dealias(^^std::meta::info)==^^decltype(^^int));
static_assert(!std::meta::has_parent(^^decltype(^^int)));
static_assert(!std::meta::has_identifier(^^decltype(^^int)));
static_assert(!std::meta::is_type_alias(^^decltype(^^int)));
static_assert(std::meta::identifier_of(^^std::meta::member_offset)=="member_offset");
int main(){}
EOF

run <<'EOF'
#include <meta>
namespace m=std::meta;
using namespace std::meta;
static_assert(m::is_namespace_alias(^^m));
static_assert(m::dealias(^^m)==^^std::meta);
static_assert(m::parent_of(^^m::info)==^^std::meta);
static_assert(m::is_type_alias(^^info));
static_assert(^^info == ^^m::info);
static_assert(m::dealias(^^info)!=^^info);
static_assert(m::parent_of(^^operators)==^^std::meta);
static_assert(m::parent_of(^^member_offset)==^^std::meta);
int main(){}
EOF

run <<'EOF'
#include <meta>
namespace m=std::meta;
static_assert(m::display_string_of(^^m::info)=="std::meta::info");
static_assert(m::display_string_of(^^m::access_context)=="std::meta::access_context");
static_assert(m::display_string_of(^^m::member_offset)=="std::meta::member_offset");
static_assert(m::display_string_of(^^m::data_member_options)=="std::meta::data_member_options");
static_assert(m::display_string_of(^^std::meta)=="std::meta");
static_assert(m::is_class_type(^^m::access_context));
static_assert(!m::is_enum_type(^^m::data_member_options));
static_assert(m::is_enum_type(^^m::operators));
static_assert(!m::is_enumerable_type(^^m::info));
static_assert(!m::has_linkage(^^decltype(^^int)));
static_assert(m::parent_of(^^m::access_context)==^^std::meta);
static_assert(m::parent_of(^^m::data_member_options)==^^std::meta);
int main(){}
EOF

run <<'EOF'
#include <meta>
#line 10 "model.hpp"
struct Shape {
    using Count=unsigned;
    typedef double Real;
};
template<class T> struct Box { T member; };
template<class T> using Vec = T[3];
int sum(int n);
int sum(int n) {return n;}
static_assert(std::meta::source_location_of(^^Shape::Count).line()==11);
static_assert(std::meta::source_location_of(^^Shape::Real).line()==12);
static_assert(std::meta::source_location_of(^^Box<int>).line()==14);
static_assert(std::meta::source_location_of(^^Vec<int>).line()==15);
static_assert(std::meta::source_location_of(^^Vec).column()==25);
static_assert(std::meta::source_location_of(^^sum).line()==17);
static_assert(std::meta::source_location_of(std::meta::parameters_of(^^sum)[0]).line()==17);
int main(){}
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

reject 'constexpr auto v=std::meta::parent_of(^^decltype(^^int));'
reject 'constexpr auto v=std::meta::identifier_of(^^decltype(^^int));'
reject 'constexpr auto v=std::meta::enumerators_of(^^std::meta::access_context).size();'
reject 'constexpr auto v=std::meta::enumerators_of(^^std::meta::info).size();'
echo 'reflection built-in metadata tests passed'
