#!/bin/sh
set -eu
c=$(realpath "$1")
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
cd "$d"

cat >promote2.cpp <<'EOF'
#include <meta>
#include <array>
#include <string_view>
constexpr auto s = std::meta::reflect_constant_string("ab");
constexpr auto a = std::meta::reflect_constant_array("ab");
constexpr char msg[] = "ab";
constexpr int xs[]={1,5,6};
constexpr auto arr = std::meta::reflect_constant_array(xs);
constexpr auto sa = std::meta::reflect_constant_array(std::array<int,3>{1,5,6});
static_assert(s==a);
static_assert(std::meta::type_of(s)==^^const char[3]);
static_assert(std::meta::type_of(std::meta::reflect_constant_string(msg))==^^const char[4]);
static_assert(std::meta::type_of(arr)==^^const int[3]);
static_assert(std::meta::is_variable(arr));
static_assert(std::meta::extract<const int*>(arr)[2]==6);
static_assert(std::meta::extract<const int(&)[3]>(arr)[1]==5);
static_assert([:arr:][0]==1);
static_assert(sa==arr);
static_assert(s==std::meta::reflect_constant_string(std::string_view("ab")));
static_assert(std::meta::type_of(std::meta::reflect_constant_array(std::array<int,0>{}))==^^const std::array<int,0>);
constexpr auto msg_ptr=std::define_static_string("abc");
constexpr auto obj=std::define_static_object(8);
struct Pt{ int x; int y; };
constexpr auto pobj=std::define_static_object(Pt{3,4});
constexpr auto aobj=std::define_static_object(xs);
static_assert(msg_ptr[1]=='b' && msg_ptr[3]==0);
static_assert(*obj==8);
static_assert(pobj->x==3);
static_assert((*aobj)[1]==5);
int main(){return msg_ptr[0]!='a'||*obj!=8||pobj->y!=4||(*aobj)[2]!=6;}
EOF

cat >promote3.cpp <<'EOF'
#include <meta>
#include <array>
#include <string_view>
#include <span>
struct Pt{ int x; int y; };
constexpr int arr[] = {1,2,3};
constexpr auto a = std::meta::reflect_constant_array(arr);
constexpr auto s = std::meta::reflect_constant_string("abc");
constexpr auto s2 = std::meta::reflect_constant_string("a\0b");
constexpr char arr2[]={'a','b','c'};
static_assert(s==std::meta::reflect_constant_string(arr2));
static_assert(s==std::meta::reflect_constant_string(std::array<char,3>{'a','b','c'}));
static_assert(s==std::meta::reflect_constant_string(std::string_view("abc")));
static_assert(std::meta::extent(std::meta::type_of(s2))==4);
static_assert(std::define_static_string("")[0]==0);
static_assert(std::define_static_string("a\0b")[2]=='b');
static_assert(std::meta::type_of(std::meta::reflect_constant_string(U"bc"))==^^const char32_t[3]);
static_assert(std::meta::type_of(std::meta::reflect_constant_string(L"bc"))==^^const wchar_t[3]);
static_assert(std::meta::type_of(std::meta::reflect_constant_string(u"bc"))==^^const char16_t[3]);
static_assert(std::meta::type_of(std::meta::reflect_constant_string(u8"bc"))==^^const char8_t[3]);
static_assert(std::meta::constant_of(a)==a);
static_assert(std::meta::is_object(std::meta::object_of(a)));
static_assert(std::meta::is_variable(std::meta::reflect_constant_array(std::array<int,0>{})));
static_assert(std::meta::extract<const char*>(s)[1]=='b');
static_assert(std::meta::reflect_constant_array(std::span<const int>{arr})==a);
static_assert(std::meta::reflect_constant_array(std::span<const int,3>{arr})==a);
consteval auto gen(int i){ int x[]={1,i,3};return std::meta::reflect_constant_array(x);}
consteval auto lit(char c){return std::define_static_string(std::array<char,2>{'a',c});}
consteval auto str(std::string_view s){return std::define_static_string(s);}
consteval auto scalar(int i){return std::define_static_object(i);}
consteval auto pt(int i){return std::define_static_object(Pt{i,3});}
static_assert(gen(2)==a);
static_assert(gen(1)!=a);
static_assert(*scalar(3)==3);
static_assert(pt(4)->x==4);
static_assert(lit('b')[1]=='b' && lit('b')[2]==0);
static_assert(str("ab")[1]=='b' && str("ab")[2]==0);
constexpr Pt pts[]={{1,2},{4,8}};
constexpr auto rp=std::meta::reflect_constant_array(pts);
static_assert(std::meta::extract<const Pt*>(rp)[1].x==4);
constexpr int more[][2]={{1,2},{3,4}};
constexpr auto grid=std::meta::reflect_constant_array(more);
static_assert([:grid:][1][0]==3);
int main(){
 auto p=std::meta::extract<const int*>(gen(8));
 auto t=lit('d');
 auto ptr=pt(9);
 return p[1]!=8 || t[1]!='d' || ptr->x!=9 || [:rp:][1].y!=8;
}
EOF

cat >promote4.cpp <<'EOF'
#include <meta>
#include <array>
#include <string_view>
#include <span>
template<class...>struct List{};
constexpr auto a=std::meta::reflect_constant_array(std::meta::template_arguments_of(^^List<int,char>));
static_assert(std::meta::extent(std::meta::type_of(a))==2);
static_assert([:a:][1]==^^char);
constexpr auto empty=std::meta::reflect_constant_array(std::span<const int>{});
static_assert(std::meta::type_of(empty)==^^const std::array<int,0>);
constexpr auto es=std::meta::reflect_constant_array(std::string_view{});
static_assert(std::meta::type_of(es)==^^const std::array<char,0>);
constexpr auto str=std::define_static_string(std::meta::identifier_of(^^List));
static_assert(str[0]=='L' && str[4]==0);
consteval auto make(int x){int a[]={1,x};return std::define_static_object(a);}
consteval auto offset(){return std::define_static_string("abc")+1;}
int v;
constexpr auto p=std::define_static_object(&v);
static_assert(*p==&v);
constexpr int* ptrs[]={&v,nullptr};
constexpr auto ps=std::meta::reflect_constant_array(ptrs);
static_assert([:ps:][0]==&v);
static_assert([:ps:][1]==nullptr);
static_assert(offset()[0]=='b');
static_assert((*make(3))[1]==3);
int main() {
 auto q=make(9);
 auto s=offset();
 auto r=std::meta::extract<int* const*>(ps);
 *r[0]=2;
 return (*q)[0]!=1 || (*q)[1]!=9 || s[0]!='b' || v!=2 || str[3]!='t';
}
EOF

cat >promote5.cpp <<'EOF'
#include <meta>
#include <vector>
#include <string>
consteval auto str(char c) {
 std::string s="ab";
 s.push_back(c);
 return std::define_static_string(s);
}
consteval auto vec(int i) {
 std::vector<int> v{2,3};
 v.push_back(i);
 return std::meta::reflect_constant_array(v);
}
static_assert(str('c')[2]=='c' && str('c')[3]==0);
static_assert([:vec(4):][2]==4);
int main(){auto p=str('d');return p[2]!='d' || [:vec(6):][2]!=6;}
EOF

cat >promote6.cpp <<'EOF'
#include <meta>
#include <vector>
#include <string>
#include <string_view>
constexpr auto a = std::meta::reflect_constant_array(std::vector<int>{2,3,4});
constexpr auto s = std::define_static_string(std::string("abc"));
static_assert([:a:][1]==3);
static_assert(s[1]=='b');
int main(){return s[2]!='c'||[:a:][2]!=4;}
EOF

cat >invalid.txt <<'EOF'
std::meta::reflect_constant_string(data)
std::meta::reflect_constant_array(2)
std::meta::reflect_constant_array(runtime)
std::meta::extract<int*>(a)
std::meta::extract<int(&)[2]>(a)
std::meta::extract<const short*>(a)
std::meta::extract<const void*>(a)
std::meta::reflect_constant_array(std::array<Bad,1>{Bad{1}})
std::meta::reflect_constant_array(std::array<const char*,1>{"ab"})
std::meta::reflect_constant_array(std::array<const wchar_t*,1>{L"ab"})
std::meta::reflect_object(L"ab")
std::meta::reflect_constant(L"ab")
std::define_static_string(data)
std::define_static_object(runtime[1])
dangling()
EOF

for compiler in "$c" ${REFLECTION_CXX:+"$REFLECTION_CXX"}; do
    for src in promote2 promote3 promote4 promote5 promote6; do
        for opt in -O0 -O3; do
            "$compiler" -std=c++26 -freflection -Werror "$opt" "$src.cpp" -o run
            ./run
        done
    done
    while read -r query; do
        cat >bad.cpp <<EOF
#include <meta>
#include <array>
#include <span>
struct Bad {mutable int x;};
constexpr int data[]={1,2};
int runtime[]={1,2};
constexpr auto a=std::meta::reflect_constant_array(data);
consteval auto dangling(){int t=3;int* p[]={&t};return std::meta::reflect_constant_array(p);}
constexpr decltype(auto) r=$query;
EOF
        if "$compiler" -std=c++26 -freflection -fsyntax-only bad.cpp >err 2>&1; then
            echo "accepted invalid query $query" >&2
            exit 1
        fi
        grep -q 'error:' err || { cat err >&2; exit 1; }
    done <invalid.txt
done
echo 'static storage reflection tests passed'
