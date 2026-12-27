#!/bin/sh
set -eu
c=$(realpath "$1")
host=${CXX:-g++}
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
cd "$d"
cat > box.hpp <<'EOF'
namespace storage::tiny {
struct Box {
    int* sequence;
    int tag;
    Box(int*, int);
    Box(const Box&);
    Box(Box&&) noexcept;
    ~Box();
    int read() const noexcept;
    void add(const Box&);
};
Box& modify(Box&, const Box*);
const Box* choose(const Box*, const Box*);
struct Point {
    int x = 23;
    double y = 4.0;
    Point();
    Point(const Point&);
    Point(Point&&);
    ~Point();
};
}
EOF
cat > library.cpp <<'EOF'
#include "box.hpp"
namespace storage::tiny {
Box::Box(int* s, int i) : sequence(s), tag(i) { *s = *s*10+i; }
Box::Box(const Box& b) : sequence(b.sequence), tag(b.tag+1) { *sequence = *sequence*10+tag; }
Box::Box(Box&& b) noexcept : sequence(b.sequence), tag(b.tag+2) { *sequence = *sequence*10+tag; }
Box::~Box() { *sequence = *sequence*10+(tag+4); }
int Box::read() const noexcept { return tag; }
void Box::add(const Box& other) { tag += other.tag; }
Box& modify(Box& a, const Box* b) { a.add(*b); return a; }
const Box* choose(const Box* a, const Box* b) { return a->tag > b->tag ? a : b; }
Point::Point() = default;
Point::Point(const Point&) = default;
Point::Point(Point&&) = default;
Point::~Point() = default;
}
EOF
cat > main.cpp <<'EOF'
#include "box.hpp"
using namespace storage::tiny;
static int early(int* seq) {
    Box a(seq, 1);
    if (a.read() == 1) {
        Box b(static_cast<Box&&>(a));
        return b.read();
    }
    return -1;
}
int main() {
    int seq = 0;
    {
        Box a(&seq, 1);
        if (seq != 1) return 1;
        {
            Box b(a);
            if (seq != 12 || b.read() != 2) return 2;
            if (choose(&a, &b) != &b) return 3;
            if (&modify(a, &b) != &a || a.read() != 3) return 4;
        }
        if (seq != 126) return 5;
    }
    if (seq != 1267) return 6;
    seq = 0;
    if (early(&seq) != 3 || seq != 1375) return 7;
    Point p;
    if (p.x != 23 || p.y != 4.0) return 8;
    p.x = 19;
    p.y = 7.5;
    Point q(p);
    if (q.x != 19 || q.y != 7.5) return 9;
    q.x = 22;
    Point r(static_cast<Point&&>(q));
    if (r.x != 22 || r.y != 7.5) return 10;
    return 0;
}
EOF
# A host-only subclass calls the base-object constructor and destructor (C2/D2).
cat > derived.cpp <<'EOF'
#include "box.hpp"
struct Derived : storage::tiny::Box {
    Derived(int* s) : Box(s, 3) {}
};
int main() {
    int seq = 0;
    { Derived d(&seq); if (seq != 3) return 1; }
    return seq != 37;
}
EOF
for o in -O0 -O3; do
    for f in library main; do
        "$host" -std=c++23 -fPIC "$o" -c "$f.cpp" -o "$f.g.o"
        "$c" --native-link -fnative-cxx -std=c++23 "$o" -c "$f.cpp" -o "$f.f.o"
    done
    for t in g f; do
        nm -g --defined-only -P "library.$t.o" | awk '$2=="T"{print $1}' | sort >"$t.nm"
        "$c" --native-link -shared -Wl,-z,defs,-z,text "library.$t.o" -o "lib$t.so"
    done
    cmp g.nm f.nm
    "$host" -std=c++23 "$o" derived.cpp -L. -lf '-Wl,-rpath,$ORIGIN' -o derived
    ./derived
    for t in g f; do
        for u in g f; do
            "$host" "main.$t.o" "library.$u.o" -o run
            ./run
            "$host" "main.$t.o" -L. "-l$u" '-Wl,-rpath,$ORIGIN' -o run
            ./run
        done
    done
done
for code in 'struct A { virtual ~A() noexcept(false); }; A::~A() noexcept(false) {}' \
            'struct B { int n; }; struct A : virtual B { A(); }; A::A() {}' \
            'struct A { int n; ~A(); }; int take(A a) { return a.n; }' \
            'struct A { unsigned n:3; }; int get(const A& a) { return a.n; }' \
            'struct __attribute__((packed)) A { char c; int n; }; int get(A* p) { return p->n; }'; do
    echo "$code" > bad.cpp
    if "$c" --native-link -fnative-cxx -c bad.cpp -o bad.o 2>err; then exit 1; fi
    grep -q 'unsupported exported C++ definition' err
done
for attr in '__attribute__((abi_tag("v1")))' '[[gnu::abi_tag("v1")]]'; do
    echo "struct $attr A { A(); }; A::A() {}" > bad.cpp
    if "$c" --native-link -fnative-cxx -c bad.cpp -o bad.o 2>err; then exit 1; fi
    grep -q 'unsupported abi_tag attribute' err
done
echo 'native C++ lifetime tests passed'
