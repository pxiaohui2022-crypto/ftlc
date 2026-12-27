#!/bin/sh
# Compare reflected definitions with ordinary C++ classes and the host.
set -eu
c=$(realpath "$1")
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
cd "$d"
cat >spec.cpp <<'EOF'
#include <meta>
#include <type_traits>
struct Generated;
constexpr auto a = std::meta::data_member_spec(^^int,{.name="id"});
constexpr auto b = std::meta::data_member_spec(^^double,{.name="mass", .alignment=16});
static_assert(std::meta::is_data_member_spec(a));
static_assert(std::meta::alignment_of(b)==16);
static_assert(std::meta::identifier_of(a)=="id");
static_assert(std::meta::type_of(b)==^^double);
consteval { std::meta::define_aggregate(^^Generated, {a,b}); }
static_assert(sizeof(Generated)==32 && alignof(Generated)==16);
static_assert(std::is_aggregate_v<Generated>);
constexpr auto fields=std::define_static_array(std::meta::nonstatic_data_members_of(^^Generated,std::meta::access_context::unchecked()));
static_assert(fields.size()==2 && fields[1]==^^Generated::mass);
static_assert(std::meta::offset_of(fields[1]).bytes==16);
static_assert(std::meta::alignment_of(fields[1])==16);
constexpr Generated g{5,3.5};
static_assert(g.id==5 && g.[:fields[1]:]==3.5);
int main(){Generated h{7,1.0};h.[:fields[0]:]+=2;return h.id!=9 || h.mass!=1.;}
EOF
cat >more.cpp <<'EOF'
#include <meta>
#include <type_traits>
struct Empty {};
struct Layout;
struct Static {
    [[no_unique_address]] Empty empty;
    unsigned mask:4;
    unsigned flag:2;
    unsigned :0;
    const int k;
    double x[3];
};
constexpr auto e=std::meta::data_member_spec(^^Empty,{.name="empty",.no_unique_address=true});
constexpr auto b=std::meta::data_member_spec(^^unsigned,{.name="mask",.bit_width=4});
static_assert(std::meta::is_bit_field(b) && std::meta::bit_size_of(b)==4);
constexpr auto c=std::meta::data_member_spec(^^unsigned,{.name="flag",.bit_width=2});
constexpr auto p=std::meta::data_member_spec(^^unsigned,{.bit_width=0});
constexpr auto q=std::meta::data_member_spec(^^const int,{.name="k"});
constexpr auto r=std::meta::data_member_spec(^^double[3],{.name="x"});
consteval { std::meta::define_aggregate(^^Layout,{e,b,c,p,q,r}); }
static_assert(sizeof(Layout)==sizeof(Static));
static_assert(alignof(Layout)==alignof(Static));
static_assert(std::meta::type_of(^^Layout::k)==^^const int);
static_assert(std::meta::bit_size_of(^^Layout::mask)==4);
static_assert(std::meta::offset_of(^^Layout::flag).total_bits()==std::meta::offset_of(^^Static::flag).total_bits());
int main(){ Layout g{{},3,1,42,{1,2,3}};return g.mask!=3 || g.flag!=1 || g.k!=42 || g.x[1]!=2;}
EOF
cat >effect.cpp <<'EOF'
#include <meta>
struct First;
union U;
consteval void ignored() { std::meta::define_aggregate(^^First,{}); }
consteval void apply(std::meta::info r,std::meta::info m) { std::meta::define_aggregate(r,{m}); }
consteval { if(false) std::meta::define_aggregate(^^First,{}); }
consteval { apply(^^First,std::meta::data_member_spec(^^long,{.name="code"})); }
consteval { std::meta::define_aggregate(^^U,{std::meta::data_member_spec(^^int,{.name="i"}),std::meta::data_member_spec(^^double,{.name="x"})}); }
static_assert(First{23}.code==23);
static_assert(sizeof(U)==8);
int main(){U u{9};return u.i!=9;}
EOF
cat >life.cpp <<'EOF'
#include <meta>
struct Counted {
  static inline int live=0;
  int n;
  explicit Counted(int v):n(v){++live;}
  Counted(const Counted& other):n(other.n){++live;}
  ~Counted(){--live;}
};
struct Holder;
consteval { std::meta::define_aggregate(^^Holder,{
    std::meta::data_member_spec(^^Counted,{.name="value"}),
    std::meta::data_member_spec(^^int&,{.name="ref"})}); }
int main(){
  int x=1;
  {
    Holder a{Counted(8),x};
    Holder b=a;
    b.ref=42;
    if (a.value.n!=8 || b.value.n!=8 || x!=42 || Counted::live!=2) return 1;
  }
  return Counted::live!=0;
}
EOF

for compiler in "$c" ${REFLECTION_CXX:+"$REFLECTION_CXX"}; do
    for source in spec more effect life; do
        "$compiler" -std=c++26 -freflection -Werror -O2 "$source.cpp" -o run
        ./run
    done
done
reject() {
    printf '%s\n' '#include <meta>' "$1" >bad.cpp
    for compiler in "$c" ${REFLECTION_CXX:+"$REFLECTION_CXX"}; do
        if "$compiler" -std=c++26 -freflection -fsyntax-only bad.cpp >err 2>&1; then
            echo "accepted invalid declaration: $1" >&2
            exit 1
        fi
        grep -q 'error:' err || { cat err >&2; exit 1; }
    done
}
reject 'constexpr auto d=std::meta::data_member_spec(^^double,{.name="v",.alignment=4});'
reject 'struct C{}; consteval{std::meta::define_aggregate(^^C,{});}'
reject 'struct C; consteval{std::meta::define_aggregate(^^const C,{});}'
reject 'struct A;consteval{std::meta::define_aggregate(^^A,{});} consteval{std::meta::define_aggregate(^^A,{});}'
reject 'struct C; constexpr auto a=std::meta::data_member_spec(^^int,{.name="x"}); consteval{std::meta::define_aggregate(^^C,{a,a});}'
reject 'constexpr auto d=std::meta::data_member_spec(^^float,{.name="v",.bit_width=8});'
reject 'constexpr auto d=std::meta::data_member_spec(^^int,{.name="2bad"});'
reject 'struct A; struct B;consteval{std::meta::define_aggregate(^^A,{std::meta::data_member_spec(^^B,{.name="u"})});}'
reject 'constexpr auto d=std::meta::data_member_spec(^^int,{.name="class"});'
reject 'constexpr auto d=std::meta::data_member_spec(^^int,{});'
reject 'struct A;consteval{std::meta::define_aggregate(^^A,{std::meta::data_member_spec(^^A,{.name="u"})});}'
reject 'constexpr auto d=std::meta::data_member_spec(^^void,{.name="v"});'
reject 'struct C; consteval{std::meta::define_aggregate(^^C,{^^int});}'
reject 'constexpr auto d=std::meta::data_member_spec(^^int,{.name="v",.bit_width=0});'
echo 'reflection generation tests passed'
