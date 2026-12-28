#!/bin/sh
set -eu
c=$(realpath "$1")
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
cd "$d"
cat >rtti.cpp <<'EOF'
#include <meta>
struct Record { int id; };
constexpr auto member = ^^Record::id;
int main() {
    return typeid(typename [: parent_of(member) :]) != typeid(Record) ||
           typeid(typename [: type_of(member) :]) == typeid(Record);
}
EOF
check() {
    for opt in -O0 -O3; do
        "$1" -std=c++26 -freflection "$opt" -Werror rtti.cpp -o rtti
        ./rtti
    done
}
check "$c"
if [ -n "${REFLECTION_CXX:-}" ]; then check "$REFLECTION_CXX"; fi
