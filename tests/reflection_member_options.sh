#!/bin/sh
set -eu
c=$(realpath "$(command -v "$1")")
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
cd "$d"
cat >options.cpp <<'EOF'
#include <meta>
struct C;
constexpr std::meta::data_member_options opt{.name="id",.alignment=8};
constexpr auto opt2=std::meta::data_member_options{.name="unit"};
consteval std::meta::info member(std::meta::data_member_options opts) {
    return std::meta::data_member_spec(^^int,opts);
}
consteval {
    std::meta::data_member_options item;
    item.name="a";
    item.alignment=8;
    std::meta::info fields[4];
    fields[0]=member(opt);
    fields[1]=member(opt2);
    fields[2]=member(item);
    item.name="b";
    fields[3]=member(item);
    std::meta::define_aggregate(^^C,fields);
}
static_assert(C{5,6,7,8}.b==8 && alignof(C)==8);
static_assert(std::meta::alignment_of(^^C::a)==8 && std::meta::alignment_of(^^C::b)==8);
int main(){C c{4,5,6,7};return c.id!=4 || c.unit!=5 || c.a!=6 || c.b!=7;}
EOF
cat >ranges.cpp <<'EOF'
#include <meta>
#include <array>
#include <initializer_list>
#include <span>
struct A;
struct B;
struct C;
struct D;
struct E;
struct F;
constexpr auto x=std::meta::data_member_spec(^^int,{.name="x"});
constexpr auto y=std::meta::data_member_spec(^^float,{.name="y"});
constexpr std::array<std::meta::info,2> specs{x,y};
constexpr std::meta::info fields[]{x,y};
constexpr std::initializer_list<std::meta::info> list{y,x};
consteval {
    std::meta::define_aggregate(^^A,specs);
    std::meta::define_aggregate(^^B,std::array<std::meta::info,0>{});
    std::meta::define_aggregate(^^C,fields);
    std::span<const std::meta::info> sp(fields,2);
    std::meta::define_aggregate(^^D,sp);
    std::span<const std::meta::info,1> tail(fields+1,1);
    std::meta::define_aggregate(^^E,tail);
    std::meta::define_aggregate(^^F,list);
}
static_assert(sizeof(B)==1 && sizeof(A)==sizeof(C));
static_assert(A{1,2.5f}.y==2.5f && C{3,1.5f}.x==3);
static_assert(D{3,1.5f}.y==1.5f && E{4.5f}.y==4.5f && F{1.5f,6}.x==6);
int main(){D d{3,1.5f};F f{d.y,d.x};return f.x!=3 || f.y!=1.5f;}
EOF
cat >injection.cpp <<'EOF'
#include <meta>
#include <string>
template<class T> struct Box { int original; };
struct C;
consteval std::meta::info add(std::meta::info type, std::string name) {
    return std::meta::define_aggregate(type,{std::meta::data_member_spec(^^int,{.name=name})});
}
consteval {
    if (std::meta::is_complete_type(^^C)) throw 1;
    auto result=add(^^C,"mass");
    if (result!=^^C) throw 2;
    if (!std::meta::is_complete_type(^^C)) throw 3;
    std::meta::define_aggregate(^^Box<long>,{std::meta::data_member_spec(^^long,{.name="x"})});
}
static_assert(C{5}.mass==5);
static_assert(Box<long>{11}.x==11 && Box<int>{4}.original==4);
int main(){return C{3}.mass!=3 || Box<long>{5}.x!=5;}
EOF
for compiler in "$c" ${REFLECTION_CXX:+"$REFLECTION_CXX"}; do
    for src in options ranges injection; do
        "$compiler" -std=c++26 -freflection -Werror -O2 "$src.cpp" -o run
        ./run
    done
done
reject() {
    printf '%s\n' '#include <meta>' "$1" >bad.cpp
    for compiler in "$c" ${REFLECTION_CXX:+"$REFLECTION_CXX"}; do
        if "$compiler" -std=c++26 -freflection -fsyntax-only bad.cpp >err 2>&1; then
            echo "accepted invalid member options: $1" >&2
            exit 1
        fi
        grep -q 'error:' err || { cat err >&2; exit 1; }
    done
}
reject 'struct X; constexpr int a[2]{}; consteval { std::meta::define_aggregate(^^X,a); }'
reject 'struct X; constexpr std::meta::info a[]={^^int}; consteval { std::meta::define_aggregate(^^X,a); }'
reject 'consteval { const std::meta::data_member_options a{.name="q"}; a.name="x"; }'
reject 'constexpr std::meta::data_member_options a{.alignment=8,.name="x"};'
reject 'constexpr std::meta::data_member_options a{.name="x",.name="y"};'
reject 'constexpr auto d=std::meta::data_member_spec(^^int,^^int);'
reject 'constexpr auto d=std::meta::data_member_spec(^^int,{.name="a",.no_unique_address=7});'
reject 'struct C; constexpr auto x=std::meta::define_aggregate(^^C,{});'
reject 'struct C; consteval { std::meta::define_aggregate(^^C,{}); throw 1; }'
echo 'member option tests passed'
