#!/bin/sh
set -eu
c=$(realpath "$1")
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
cd "$d"

cat >common.h <<'EOF'
#include <meta>
using namespace std::meta;
struct Row {};
struct Record: Row { info type; int n; };
constexpr Record record{.type=^^int,.n=7};
constexpr int k=4;
enum class One{value};
enum class Empty{};
template<class T> constexpr const void* erase(const T* p){return p;}
consteval const Row& as_row(const Record& r){return r;}
EOF

cat >ok.cpp <<'EOF'
#include "common.h"
constexpr const Record& same=record;
constexpr const info* type=&record.type;
constexpr const info& alias=record.type;
constexpr Row copy=record;
constexpr const void* ptr=erase(&k);
constexpr auto nil=erase((info*)nullptr);
static_assert(ptr==&k && nil==nullptr);
static_assert(*type==alias);
static_assert(alias==^^int);
constexpr auto list=std::define_static_array(enumerators_of(^^One));
static_assert(list[0]==^^One::value);
struct Typed{info tag;const void* p;};
constexpr Typed allowed{^^int,&record};
static constexpr auto* p=&record.type;
constexpr auto* const* q=&p;
static_assert(**q==^^int);
int main(){
    constexpr auto empty=enumerators_of(^^Empty);
    static_assert(empty.empty());
    constexpr auto n=erase((info*)nullptr);
    return n!=nullptr || *static_cast<const int*>(ptr)!=4;
}
EOF

cat >invalid.txt <<'EOF'
constexpr const Row& q=record;
constexpr const Row& q=as_row(record);
constexpr const int& q=record.n;
constexpr const void* q=erase(&record.type);
constexpr const void* q=&record.type+1;
constexpr const int* q=&record.n;
void f(){static constexpr auto q=erase(&record);}
void f(){constexpr auto q=erase(&record.type);}
void f(){constexpr const Row& q=record;}
void f(){constexpr auto *p=&k; constexpr auto **q=&p;}
void f(){constexpr auto *p=&k; constexpr auto *const *q=&p;}
consteval void f(){static constexpr auto *p=&record.type;constexpr auto **q=&p;}
template<int>void f(){constexpr auto v=enumerators_of(^^One);} void g(){f<1>();}
void f(){static constexpr auto v=enumerators_of(^^One);}
consteval auto f(){auto v=enumerators_of(^^One);v.clear();return v;} constexpr auto q=f();
EOF

reject() {
    printf '#include "common.h"\n%s\n' "$1" >bad.cpp
    if "$compiler" -std=c++26 -freflection -fsyntax-only bad.cpp >err 2>&1; then
        echo "accepted invalid result: $1" >&2
        exit 1
    fi
    grep -q 'error:' err || { cat err >&2; exit 1; }
    if grep -q 'internal compiler error' err; then cat err >&2; exit 1; fi
}
for compiler in "$c" ${REFLECTION_CXX:+"$REFLECTION_CXX"}; do
    for opt in -O0 -O3; do
        "$compiler" -std=c++26 -freflection -Werror "$opt" ok.cpp -o run
        ./run
    done
    while read -r source; do reject "$source"; done <invalid.txt
done

# P2996R13 [expr.const]/22.2.5 also covers constituents. GCC 16.2
# currently accepts some pointers hidden in ordinary class values.
compiler="$c"
reject 'struct Box{const void* p;}; constexpr Box q{&record};'
reject 'struct Box{const int& p;}; constexpr Box q{record.n};'
reject 'struct Box{const void* p;}; consteval Box hide(){return {&record};} constexpr Box q=hide();'
echo 'reflection constant expression result tests passed'
