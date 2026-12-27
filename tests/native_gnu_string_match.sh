#!/bin/sh
# Compare the string, view, C string and character overloads with libstdc++.
set -eu
c=$(realpath "$1")
host=${CXX:-g++}
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
cd "$d"
cat >api.cpp <<'EOF'
#include <string>
#include <string_view>
#include <type_traits>
using S=std::string;
using V=std::string_view;
static_assert(std::is_convertible_v<const S&,V>);
static_assert(!std::is_convertible_v<V,S>);
int match(const S& s,const S& needle,char c) {
    V v=needle;
    static_assert(noexcept(s.starts_with(v)) && noexcept(s.ends_with(v)) && noexcept(s.contains(v)));
    static_assert(noexcept(s.starts_with(c)) && noexcept(s.ends_with(c)) && noexcept(s.contains(c)));
    const char* p=needle.c_str();
    if (v.data()!=needle.data() || v.size()!=needle.size()) return -1;
    return s.starts_with(needle) | (s.ends_with(needle)<<1) | (s.contains(needle)<<2)
         | (s.starts_with(v)<<3) | (s.ends_with(v)<<4) | (s.contains(v)<<5)
         | (s.starts_with(p)<<6) | (s.ends_with(p)<<7) | (s.contains(p)<<8)
         | (s.starts_with(c)<<9) | (s.ends_with(c)<<10) | (s.contains(c)<<11);
}
bool aliases(const S& s) {
    V empty{};
    if (!s.starts_with(empty) || !s.ends_with(empty) || !s.contains(empty)) return false;
    if (!s.starts_with("") || !s.ends_with("") || !s.contains("")) return false;
    if (s.size()<2) return true;
    V prefix(s.data(),s.size()-1);
    V suffix(s.data()+1,s.size()-1);
    return s.starts_with(prefix) && s.ends_with(suffix) && s.contains(prefix) && s.contains(suffix);
}
EOF
cat >host.cpp <<'EOF'
#include <cassert>
#include <string>
#include <string_view>
using S=std::string;
using V=std::string_view;
int match(const S&,const S&,char);
bool aliases(const S&);
static int expected(V s,V needle) {
    return s.starts_with(needle) | (s.ends_with(needle)<<1) | (s.contains(needle)<<2);
}
int main() {
    const S values[]={"","abc","a","bc","b","xyz",S("\0",1),S("a\0b",3),S("ab\0",3),
                      S("\0ab",3),S(1,char(255)),S(15,'x'),S(16,'x'),S(256,'x')};
    for (const S& a:values) {
        assert(aliases(a));
        for (const S& b:values) {
            for (char c: {'a','b','x','\0',char(255)}) {
                int v=expected(a,b);
                int mask=v|(v<<3)|(expected(a,b.c_str())<<6)|(expected(a,V(&c,1))<<9);
                assert(match(a,b,c)==mask);
            }
        }
    }
}
EOF
"$host" -std=c++23 -O2 -c host.cpp -o host.o
for mode in host -O0 -O3; do
    if [ "$mode" = host ]; then
        "$host" -std=c++23 -O2 -c api.cpp -o api.o
    else
        "$c" --native-link -fnative-cxx -fgnu-string-abi -std=c++23 "$mode" -c api.cpp -o api.o
    fi
    "$host" host.o api.o -o run
    ./run
done
echo 'native GNU string match tests passed'
