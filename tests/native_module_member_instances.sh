#!/bin/sh
# Exercise three importers of the same partition. Methods and a static
# member have explicit owners, other data is instantiated independently.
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
    Item(int i) noexcept : n(note(i)) {}
    ~Item() noexcept {note(-n);}
};
export template<class T> inline Item object{1};
export template<class T> T inc(T n) {return n+1;}
export using Fn = int(*)(int);
export template<class T> inline thread_local Item tls{99};
template<> thread_local Item tls<int>{5};
export template<class T> struct Box {
    inline static Item shared{2};
    static Item outside;
    inline static thread_local Item local{4};
    inline static Item owned{6};
    static T bump(T n){return n+2;}
    T value;
    Box(T v):value(v){}
    ~Box(){note(8);}
    int get(T i) const;
    T operator-(T i)const {return value-i;}
    int get(double i) const {return int(i)-value;}
};
template<class T> Item Box<T>::outside{3};
template<class T> int Box<T>::get(T i) const {return i+value;}
extern template Item Box<int>::owned;
extern template int Box<int>::get(int) const;
extern template int Box<int>::operator-(int) const;
extern template Box<int>::Box(int);
extern template Box<int>::~Box();
EOF
cat >store.cpp <<'EOF'
export module store;
export import :part;
EOF
cat >impl.cpp <<'EOF'
module store;
template Item Box<int>::owned;
template int Box<int>::get(int) const;
template int Box<int>::operator-(int) const;
template Box<int>::Box(int);
template Box<int>::~Box();
EOF
for id in first second third; do
    cat >"$id.cpp" <<EOF
import store;
extern "C" Fn ${id}_address(int i) {
    if(i)return &Box<int>::bump;
    return &inc<int>;
}
extern "C" int* $id(int i){
    Box<int> box(i);
    if(box.get(7)!=7+i || box.get(10.0)!=10-i || box-1!=i-1)return nullptr;
    if(i==1)return &object<int>.n;
    if(i==2)return &Box<int>::shared.n;
    if(i==3)return &Box<int>::outside.n;
    if(i==4)return &Box<int>::local.n;
    if(i==5)return &tls<int>.n;
    return &Box<int>::owned.n;
}
EOF
done
cat >driver.cpp <<'EOF'
#include <cassert>
#include <cstdio>
#include <pthread.h>
extern "C" int* first(int);
extern "C" int* second(int);
extern "C" int* third(int);
using Fn = int(*)(int);
extern "C" Fn first_address(int);
extern "C" Fn second_address(int);
extern "C" Fn third_address(int);
extern "C" int note(int n) noexcept {std::printf("%d\n",n);return n;}
void* worker(void*){
    for (int i=1;i<=6;++i) {
        int* p=first(i);
        assert(p && *p==i && p==second(i) && p==third(i));
    }
    return nullptr;
}
int main(){
    for(int i=0;i<2;++i){
        Fn fn=first_address(i);
        assert(fn==second_address(i) && fn==third_address(i) && fn(7)==8+i);
    }
    pthread_t thread;
    assert(!pthread_create(&thread,nullptr,worker,nullptr));
    assert(!pthread_join(thread,nullptr));
}
EOF
"$host" -pthread -c driver.cpp -o driver.o
for opt in -O0 -O3; do
    for unit in part store impl first second third; do
        "$host" -std=c++23 -fmodules-ts -fPIC "$opt" -c "$unit.cpp" -o "$unit.g.o"
        "$c" -std=c++23 -fmodules -fPIC "$opt" -c "$unit.cpp" -o "$unit.f.o"
    done
    for side in g f; do
        nm -P -g "impl.$side.o" | awk '$2~/^[uW]$/ && $1!~/^_ZTW/{print $1,$2}' | sort >"$side.names"
        nm -P -g "part.$side.o" | grep -q '^_ZTHW5store3tlsIiE T '
        nm -P -g "part.$side.o" | grep -q '^_ZW5store3tlsIiE B '
    done
    cmp g.names f.names
    test "$(wc -l <f.names)" -eq 8
    for importer in first second third; do
        nm -P -g "$importer.f.o" | grep -q '^_ZNW5store3BoxIiE5ownedE U'
        nm -P -g "$importer.f.o" | grep -q '^_ZW5store3tlsIiE U'
        nm -P -g "$importer.f.o" | grep -q '^_ZW5store3incIiET_S1_ W'
        nm -P -g "$importer.f.o" | grep -q '^_ZNW5store3BoxIiE4bumpEi W'
    done
    for a in g f; do
        for b in g f; do
            for order in 'first second third' 'third second first'; do
                set -- $order
                "$host" -pthread -Wl,-z,text driver.o "$1.$a.o" "$2.$b.o" "$3.$b.o" "impl.$a.o" "store.$b.o" "part.$a.o" -o run
                ./run >actual
                nm -P -g run | awk '$1=="_ZW5store3incIiET_S1_"{a++} $1=="_ZNW5store3BoxIiE4bumpEi"{b++}
                    $1=="_ZW5store6objectIiE"{c++} END{exit !(a==1 && b==1 && c==1)}'
                awk '
                    $1==8 {calls++; next}
                    $1>0 && $1<=6 {if (++seen[$1]!=1) exit 1; next}
                    $1<0 && $1>=-6 {if (seen[-$1]!=1 || ++gone[-$1]!=1) exit 1; next}
                    {exit 1}
                    END {if (calls!=18) exit 1; for(i=1;i<=6;i++) if(seen[i]!=1 || gone[i]!=1) exit 1}
                ' actual
            done
        done
    done
done
echo 'native module member instantiation tests passed'
