#!/bin/sh
# Dispatch a common specialization through two translation units. Neither
# compiler shares its module representation with the other.
set -eu
export LC_ALL=C
c=$(realpath "$1")
host=${CXX:-g++}
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
cd "$d"
cat >part.cpp <<'EOF'
export module store:part;
extern "C" int note(int) noexcept;
export struct Item {
    int n;
    Item(int v) noexcept : n(note(v)) {}
    ~Item() noexcept {note(-n);}
};
export template<class T> inline thread_local Item object{1};
export template<class T> struct Box {
    inline static thread_local Item item{2};
    inline static thread_local Item unused{99};
    static thread_local Item outside;
};
template<class T> thread_local Item Box<T>::outside{3};
export template<class T> inline thread_local int value=note(4);
EOF
cat >store.cpp <<'EOF'
export module store;
export import :part;
export int* addr(int);
EOF
cat >impl.cpp <<'EOF'
module store;
int* addr(int i){
    if(i==0)return &object<int>.n;
    if(i==1)return &Box<int>::item.n;
    if(i==2)return &Box<int>::outside.n;
    return &value<int>;
}
EOF
cat >user.cpp <<'EOF'
import store;
extern "C" int check(int n) {
    int* p[]={&object<int>.n, &Box<int>::item.n, &Box<int>::outside.n, &value<int>};
    for(int i=0;i<4;++i) {
        if(p[i]!=addr(i) || *p[i]!=i+1+n)return 1;
        ++*p[i];
    }
    return 0;
}
EOF
cat >driver.cpp <<'EOF'
#include <cassert>
#include <pthread.h>
extern "C" int check(int);
thread_local int id=-1;
int records[4][16], counts[4];
extern "C" int note(int n) noexcept {
    assert(id>=0 && counts[id]<16);
    records[id][counts[id]++]=n;
    return n;
}
void* worker(void* p) {
    id=*(int*)p;
    assert(!counts[id]);
    assert(!check(0) && !check(1));
    return nullptr;
}
int main(){
    int ids[]={0,1,2,3};
    pthread_t threads[4];
    for(int i:ids)assert(!pthread_create(threads+i,nullptr,worker,ids+i));
    for(int i:ids){
        assert(!pthread_join(threads[i],nullptr));
        assert(counts[i]==7);
        int seen=0,top=0,stack[3];
        for(int j=0;j<4;++j) {
            int k=records[i][j];
            assert(k>=1 && k<=4 && !(seen&(1<<k)));
            seen|=1<<k;
            if(k!=4)stack[top++]=-(k+2);
        }
        for(int j=4;j<7;++j)assert(records[i][j]==stack[--top]);
    }
}
EOF
"$host" -pthread -c driver.cpp -o driver.o
for opt in -O0 -O3; do
    for f in part store impl user; do
        "$host" -std=c++23 -fmodules-ts -fPIC "$opt" -c "$f.cpp" -o "$f.g.o"
        "$c" -std=c++23 -fmodules -fPIC "$opt" -c "$f.cpp" -o "$f.f.o"
    done
    for side in g f; do
        readelf -sW "impl.$side.o" | awk '$4=="TLS" && $5=="UNIQUE" || $4=="FUNC" && $8~/^_ZTH/ {print $4,$5,$8}' | sort >"$side.names"
    done
    cmp g.names f.names
    test "$(wc -l <f.names)" -eq 12
    for a in f g; do
        for b in f g; do
            "$host" -pthread -Wl,-z,text driver.o "impl.$a.o" "user.$b.o" "store.$a.o" "part.$b.o" -o run
            ./run
        done
    done
done
cat >bad.cpp <<'EOF'
export module bad;
extern int fail();
export template<class T> inline thread_local int value=fail();
export int use(){return value<int>;}
EOF
if "$c" -fmodules -std=c++23 -c bad.cpp -o bad.o 2>error; then
    echo 'incorrectly accepted throwing template TLS initialization' >&2
    exit 1
fi
grep -q 'potentially throwing TLS initialization' error
echo 'native module template TLS tests passed'
