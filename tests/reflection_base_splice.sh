#!/bin/sh
# A reflected base relationship selects one edge in the class hierarchy.
set -eu
ulimit -c 0
c=$(realpath "$1")
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
cd "$d"
cat >defs.hpp <<'EOF'
#include <meta>
#include <type_traits>
#include <utility>
using namespace std::meta;
struct Header {
    int id;
    enum State { idle = 3, busy = 8 };
    enum class Mode { fast };
};
struct Payload { int value; mutable int reads; };
struct Packet : Header, Payload {};
struct Envelope : Packet {};
struct Sealed : private Header {};
constexpr auto ctx = access_context::unchecked();
constexpr auto payload = bases_of(^^Packet, ctx)[1];
using Base = [:type_of(bases_of(^^Packet, ctx)[0]):];
static_assert(std::is_same_v<Base, Header>);
EOF
cat >test.cpp <<'EOF'
#include "defs.hpp"
template<info Edge> constexpr int change() {
    Packet packet{{4}, {5, 0}};
    auto* ptr = &packet.[:Edge:];
    ++ptr->value;
    return packet.id*10 + packet.value;
}
static_assert(change<payload>() == 46);
struct Root { virtual constexpr int kind() const { return 1; } };
struct Child : Root { constexpr int kind() const override { return 2; } };
constexpr Child child;
static_assert(child.[:^^Root::kind:]() == 2);
static_assert(child.[:^^Root:]::kind() == 1);
template<class T> struct Cell { int value; };
struct Number : Cell<int> {};
struct Left : virtual Header {};
struct Right : virtual Header {};
struct Both : Left, Right {};
int calls;
int destroyed;
struct Tracked : Header { ~Tracked() { ++destroyed; } };
Packet packet{};
Packet& read() { ++calls; return packet; }
int main() {
    const Packet fixed{};
    static_assert(std::is_same_v<decltype((fixed.[:payload:])), const Payload&>);
    static_assert(std::is_same_v<decltype((std::move(fixed).[:payload:])), const Payload&&>);
    ++fixed.[:payload:].reads;
    if (fixed.reads != 1) return 1;
    Number n{};
    n.template [:^^Cell:]<int>::value = 5;
    if (n.value != 5) return 2;
    packet.[:^^Payload:]::value = 7;
    auto state = read().[:^^Header::State::busy:];
    if (state != 8 || calls != 1 || packet.value != 7) return 3;
    if ((&packet)->[:^^Header::idle:] != 3) return 4;
    Both both;
    both.id = 2;
    Left& left = both;
    Right& right = both;
    Header& a = left.[:bases_of(^^Left,ctx)[0]:];
    Header& b = right.[:bases_of(^^Right,ctx)[0]:];
    ++a.id;
    if (&a != &b || b.id != 3 || &a != static_cast<Header*>(&both)) return 5;
    auto id = Tracked{{19}}.[:bases_of(^^Tracked, ctx)[0]:].id;
    if (id != 19 || destroyed != 1) return 6;
    Sealed sealed{};
    Header& h = sealed.[:bases_of(^^Sealed,ctx)[0]:];
    h.id = 23;
    return h.id != 23;
}
EOF
cat >bad.txt <<'EOF'
void f() { Header h{}; auto& x = h.[:payload:]; }
void f() { Payload p{}; auto x = p.[:^^Header::busy:]; }
void f() { Header h{}; auto x = h.[:^^Header::Mode::fast:]; }
void f() { Header h{}; h.[:^^Payload:]::id = 2; }
void f() { const Packet p{}; p.[:payload:].value = 5; }
void f() { const Envelope e{}; e.value = 5; }
void f() { const Envelope e{}; ++e.[:^^Payload::value:]; }
struct Other : Packet {}; struct Multi : Envelope, Other {}; void f(Multi& m) { auto& p = m.[:payload:]; }
EOF
for compiler in "$c" ${REFLECTION_CXX:+"$REFLECTION_CXX"}; do
    for opt in -O0 -O3; do
        "$compiler" -std=c++26 -freflection "$opt" -Werror test.cpp -o test
        ./test
        if [ "$compiler" = "$c" ]; then
            "$compiler" --native-link -std=c++26 -freflection "$opt" -Werror test.cpp -o native
            ./native
        fi
    done
    while IFS= read -r source; do
        printf '%s\n' '#include "defs.hpp"' "$source" >bad.cpp
        if "$compiler" -std=c++26 -freflection -fsyntax-only bad.cpp >err 2>&1; then
            echo "unexpected acceptance by $compiler: $source" >&2
            exit 1
        fi
        grep -q 'error:' err && ! grep -q 'internal compiler error' err || { cat err >&2; exit 1; }
    done <bad.txt
done
echo 'C++26 base and enumerator splice tests passed'
