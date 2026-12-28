#!/bin/sh
set -eu
c=$(realpath "$1")
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
host=${CXX:-g++}
cd "$d"
cat >record.hpp <<'EOF'
extern "C" void record(void*,int) noexcept;
extern "C" void fail_if(int);
struct Value {
    unsigned long x;
    Value(unsigned long n) : x(n) { record(this,1); }
    Value(const Value& other) : x(other.x+7) { record(this,2); }
    ~Value() { record(this,3); }
};
Value wrap(Value);
int consume(Value,long,long,long,long,long,Value,int);
template<class T> struct Box {
    T* p;
    Box(T* v) : p(v) {}
    Box(const Box& b) : p(b.p) {}
    ~Box() { p=0; }
};
template<class T> struct View { Box<T> first, last; };
template<class T> struct Pair { T a,b; };
Box<int> advance(Box<int>, int);
int width(View<Pair<int>>);
struct Tree { Tree* children[2]; int n; };
int sum(Tree*);
struct Word {
    int n;
    Word(int value): n(value) {}
    Word(const Word& w): n(w.n+1) {}
    ~Word() { n=0; }
};
Word bump(Word);
EOF
cat >provider.cpp <<'EOF'
#include "record.hpp"
Value wrap(Value v) {
    fail_if((int)v.x);
    return Value(v.x+2);
}
int consume(Value v,long a,long b,long c,long d,long e,Value tail,int k) {
    return (int)v.x+a+2*b+3*c+4*d+5*e+tail.x+k;
}
Box<int> advance(Box<int> v,int n) { return Box<int>(v.p+n); }
int width(View<Pair<int>> v) { return v.last.p-v.first.p; }
int sum(Tree* t) { return t ? t->n+sum(t->children[0])+sum(t->children[1]) : 0; }
Word bump(Word w) { return Word(w.n+4); }
EOF
cat >client.cpp <<'EOF'
#include "record.hpp"
static void* active[6];
static int copies,live,deleted,invalid;
extern "C" void record(void* p,int tag) noexcept {
    int i=0;
    while(i<live && active[i]!=p) ++i;
    if(tag==3) {
        if(i==live) { invalid=1; return; }
        active[i]=active[--live];
        ++deleted;
    } else {
        if(i!=live || live==6) { invalid=1; return; }
        active[live++]=p;
        if(tag==2) ++copies;
    }
}
extern "C" void fail_if(int value) { if(value==107) throw 73; }
int main() {
    {
        Value a(5);
        Value b=wrap(a);
        if(a.x!=5||b.x!=14||live!=2||copies!=1||deleted!=1) return 1;
        if(consume(a,1,2,3,4,5,b,6)!=94) return 2;
        if(live!=2||copies!=3||deleted!=3) return 3;
        Value bad(100);
        try { Value x=wrap(bad); return 4; } catch(int e){if(e!=73)return 5;}
        if(live!=3||copies!=4||deleted!=4) return 6;
    }
    if(invalid||live!=0||deleted!=7) return 7;
    int x[3]={1,5,6};
    Box<int> p(x);
    Box<int> next=advance(p,2);
    if(*next.p!=6 || *p.p!=1) return 8;
    Word w(4);
    Word q=bump(w);
    if(q.n!=9 || w.n!=4) return 9;
    Pair<int> pairs[3]={};
    View<Pair<int>> v={pairs,pairs+3};
    if(width(v)!=3 || v.first.p!=pairs) return 10;
    Tree leaf={{},7}, root={{&leaf,0},3};
    return sum(&root)!=10;
}
EOF
for opt in -O0 -O3; do
    for file in provider client; do
        "$host" -std=c++23 -fPIC "$opt" -c "$file.cpp" -o "$file.g.o"
        "$c" --native-link -fnative-cxx -std=c++23 "$opt" -c "$file.cpp" -o "$file.f.o"
    done
    for p in f g; do
        for t in g f; do
            "$host" "provider.$p.o" "client.$t.o" -o run
            ./run
        done
    done
done
cat >unsupported.cpp <<'EOF'
struct alignas(16) Over { int n; Over(const Over&); ~Over(); };
int consume(Over v) { return v.n; }
EOF
if "$c" --native-link -fnative-cxx -c unsupported.cpp -o unsupported.o >err 2>&1; then exit 1; fi
grep -q 'unsupported exported C++ definition' err
echo 'native nontrivial record tests passed'
