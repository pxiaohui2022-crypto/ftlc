#!/bin/sh
# Exercise the three [stmt.expand] paths and their interaction with reflection.
set -eu
ulimit -c 0
c=$(realpath "$1")
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
cd "$d"
cat >expand.cpp <<'EOF'
#include <tuple>
#include <type_traits>
#include <meta>

struct Row { int x; short y; };
struct Table { Row a, b; };
struct Derived : Row {};
struct Flags { int low : 3; unsigned : 2; unsigned high : 4; };
constexpr Row digits{1, 2};
consteval int bytes(Row row) {
    int n = 0;
    template for (auto field : row) { n += sizeof(field); }
    return n;
}
static_assert(bytes({}) == sizeof(int) + sizeof(short));
template<class T, class F> constexpr void visit(T& object, F f) {
    template for (constexpr auto m : std::define_static_array(
        std::meta::nonstatic_data_members_of(^^T, std::meta::access_context::unchecked()))) {
        f(object.[:m:]);
    }
}
int calls;
Row& next_row(Table& t) { ++calls; return t.a; }
int records() {
    Table t{{1,2},{3,4}};
    visit(t, [](auto& r) { visit(r, [](auto& x) { ++x; }); });
    int n = 0;
    template for (constexpr auto m : std::define_static_array(
        std::meta::nonstatic_data_members_of(^^Table, std::meta::access_context::unchecked()))) {
        template for (constexpr auto f : std::define_static_array(
            std::meta::nonstatic_data_members_of(std::meta::type_of(m), std::meta::access_context::unchecked()))) {
            n = 10*n + t.[:m:].[:f:];
        }
    }
    if (n != 2345) return 1;
    template for (auto& field : next_row(t)) { ++field; }
    if (calls != 1 || t.a.x != 3 || t.a.y != 4) return 2;
    Derived d{{1,2}};
    template for (auto& field : d) { ++field; }
    if (d.x != 2 || d.y != 3) return 3;
    int value = 4;
    struct Alias { mutable int x; int& y; };
    const Alias a{3, value};
    template for (auto& field : a) { ++field; }
    if (a.x != 4 || value != 5) return 4;
    n = 0;
    template for (auto&& field : digits) {
        static_assert(std::is_lvalue_reference_v<decltype(field)>);
        static_assert(std::is_const_v<std::remove_reference_t<decltype(field)>>);
        n = 10*n + field;
    }
    template for (auto&& field : Row{3,4}) {
        static_assert(std::is_rvalue_reference_v<decltype(field)>);
        n = 10*n + field;
    }
    Flags flags{2,3};
    template for (auto v : flags) { n = 10*n + v; }
    return n == 123423 ? 0 : 5;
}

int gets;
struct Duo {
    int x, y;
    template<unsigned long I> int& get() {
        ++gets;
        if constexpr (I == 0) return x;
        else return y;
    }
};
template<> struct std::tuple_size<Duo> : std::integral_constant<int, 2> {};
template<unsigned long I> struct std::tuple_element<I, Duo> { using type = int; };
template<class T> void increment(T& t) {
    auto& [...items] = t;
    items...[1] += items...[0];
}
template<class T> int reduce(T& t) {
    int n = 0;
    template for (auto& [x, ...tail] : t) {
        x += tail...[0];
        n += x + tail...[1];
    }
    return n;
}
struct Last { constexpr operator unsigned long() const { return 1; } };
template<class... T> constexpr int select(T... args) { return args...[Last{}]; }
static_assert(select(1,9) == 9);
int tuples() {
    Duo d{1,2};
    template for (auto& v : d) {
        if (gets != 2) return 1;
        ++v;
        break;
    }
    if (d.x != 2 || d.y != 2 || gets != 2) return 2;
    increment(d);
    if (d.y != 4 || gets != 4) return 3;
    int a[2][3]{{1,2,3},{4,5,6}};
    if (reduce(a) != 21 || a[1][0] != 9) return 4;
    int n = 0;
    template for (auto&& v : std::tuple{5, 6L}) {
        static_assert(std::is_rvalue_reference_v<decltype(v)>);
        n = 10*n + v;
    }
    return n == 56 ? 0 : 5;
}

// A distinct sentinel has no operator-. The named iterator is an lvalue.
struct End {};
int made, destroyed;
struct It {
    int n;
    constexpr It(int x) : n(x) { if (!std::is_constant_evaluated()) ++made; }
    constexpr ~It() { if (!std::is_constant_evaluated()) ++destroyed; }
    constexpr bool operator!=(End) const { return n != 5; }
    constexpr It& operator++() { ++n; return *this; }
    constexpr int operator-(const It& rhs) const { return n - rhs.n; }
    constexpr It operator+(int i) const { return It(n + i); }
    constexpr const int& operator*() & { return n; }
    constexpr int operator*() && { return -n; }
};
struct Range {
    constexpr It begin() const { return It(1); }
    constexpr End end() const { return {}; }
    template<unsigned long> int get() const { return 77; }
};
template<> struct std::tuple_size<Range> : std::integral_constant<int, 1> {};
template<> struct std::tuple_element<0, Range> { using type = int; };
int ranges() {
    int sum = 0;
    template for (const auto& i : Range{}) {
        if (made - destroyed != 2) return 1;
        if (i == 2) continue;
        sum += i;
        if (i == 3) break;
    }
    return sum == 4 && made == 4 && destroyed == 4 ? 0 : 2;
}
int main() {
    if (int r = records()) return r;
    if (int r = tuples()) return 10+r;
    if (int r = ranges()) return 20+r;
    return 0;
}
EOF
for compiler in "$c" ${REFLECTION_CXX:+"$REFLECTION_CXX"}; do
    for opt in -O0 -O3; do
        "$compiler" -std=c++26 -freflection "$opt" -Werror expand.cpp -o run
        ./run
        if [ "$compiler" = "$c" ]; then
            "$compiler" --native-link -std=c++26 -freflection "$opt" -Werror expand.cpp -o native
            ./native
        fi
    done
done
reject() {
    printf '%s\n' "$1" >bad.cpp
    for compiler in "$c" ${REFLECTION_CXX:+"$REFLECTION_CXX"}; do
        if "$compiler" -std=c++26 -fsyntax-only bad.cpp >err 2>&1; then
            echo "unexpected acceptance by $compiler: $1" >&2
            exit 1
        fi
        grep -q 'error:' err || { cat err >&2; exit 1; }
    done
}
reject 'union U {int i; float f;}; void f(U& u){template for (auto x : u) { (void)x; }}'
reject 'struct A {int i;}; struct B:A {int j;}; void f(B& b){template for (auto x : b) { (void)x; }}'
reject 'class C {int i;}; void f(C& c){template for (auto x : c) { (void)x; }}'
reject 'struct S {int x; union{int i; float f;};}; void f(S& s){template for (auto x : s) { (void)x; }}'
reject 'struct S {int x;}; void f(const S& s){template for (auto& x : s) { ++x; }}'
reject 'struct S {int x;}; void f(){template for (auto& x : S{1}) { ++x; }}'
reject '#include <tuple>
void f(){template for (auto& x : std::tuple{1,2}) { ++x; }}'
reject 'enum class I { one=1 }; template<class...T> int f(T...x){return x...[I::one];} int main(){return f(1,2);}'
reject 'struct I {constexpr operator double()const{return 1.0;}};
template<class...T> int f(T...x){return x...[I{}];} int main(){return f(1,2);}'
reject 'enum class I { one=1 }; template<class...T> using item = T...[I::one]; using bad = item<int,short>;'
echo 'C++26 expansion decomposition, iterator and binding pack checks passed'
