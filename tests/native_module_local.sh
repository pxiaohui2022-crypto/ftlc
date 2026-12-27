#!/bin/sh
set -eu
export LC_ALL=C
ulimit -c 0
c=$(realpath "$1")
host=${CXX:-g++}
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
cd "$d"
build() { "$c" -std=c++23 -fmodules "$@"; }
cat > lib.cpp <<'EOC'
export module local;
extern "C" int ticket(int);
extern "C" void stop(int);
export namespace lib {
struct State {
    int n;
    State(int k):n(ticket(k)){}
    ~State(){stop(n);}
};
template<class T> T& shared(const T& v){static T n=ticket(v); return n;}
template<int N> auto& tagged(){static int n=ticket(N); return n;}
template<class T> T& per_thread(int k){static thread_local T s{k}; return s;}
template<class T> struct Owner {
    static T& get(){static T n=ticket(4); return n;}
    template<class U> static T& member(U v){static T n=ticket(v); return n;}
};
}
EOC
printf 'import local;\n' > user.cpp
for side in lib user; do
    cat >> "$side.cpp" <<EOC
extern "C" void access_$side(int** out) {
    out[0]=&lib::shared(1);
    out[1]=&lib::tagged<2>();
    out[2]=&lib::tagged<3>();
    out[3]=&lib::Owner<int>::get();
    out[4]=&lib::Owner<int>::member(5);
    out[5]=&lib::per_thread<lib::State>(6).n;
}
EOC
done
cat > main.cpp <<'EOC'
#include <atomic>
#include <cassert>
#include <pthread.h>
extern "C" void access_lib(int**), access_user(int**);
std::atomic<int> starts[7], stops, sum;
extern "C" int ticket(int k){++starts[k];return k;}
extern "C" void stop(int n){++stops;sum+=n;}
pthread_barrier_t barrier;
int* slots[4][6];
void* worker(void* arg) {
    int k=*(int*)arg;
    int** first=slots[k];
    int* other[6];
    pthread_barrier_wait(&barrier);
    (k%2?access_lib:access_user)(first);
    pthread_barrier_wait(&barrier);
    for(int i=0;i<6;++i){
        assert(*first[i]==i+1);
        for(int j=0;j<4;++j)
            if(j!=k) assert((first[i]==slots[j][i])==(i!=5));
    }
    *first[5]+=k;
    (k%2?access_user:access_lib)(other);
    for(int i=0;i<6;++i) assert(first[i]==other[i]);
    assert(*other[5]==6+k);
    pthread_barrier_wait(&barrier);
    return nullptr;
}
int main(){
    pthread_t threads[4];
    int ids[]={0,1,2,3};
    assert(!pthread_barrier_init(&barrier,nullptr,4));
    for(int i:ids) assert(!pthread_create(threads+i,nullptr,worker,ids+i));
    for(auto t:threads) assert(!pthread_join(t,nullptr));
    for(int i=1;i<=5;++i) assert(starts[i]==1);
    assert(starts[6]==4 && stops==4 && sum==30);
}
EOC
"$host" -pthread -c main.cpp -o main.o
for opt in -O0 -O3; do
    for f in lib user; do
        "$host" -std=c++23 -fmodules-ts -fPIC "$opt" -c "$f.cpp" -o "$f.g.o"
        build -fPIC "$opt" -c "$f.cpp" -o "$f.f.o"
        for side in f g; do
            nm -g "$f.$side.o" | grep -q ' u _ZGVZN3libW5local6sharedIiEERT_RKS2_E1n$'
            nm -g "$f.$side.o" | grep -q ' u _ZZN3libW5local6taggedILi2EEERDavE1n$'
            readelf -Ws "$f.$side.o" | grep 'TLS .*UNIQUE' | grep -q '10per_thread.*E1s$'
        done
    done
    for side in f g; do
        for user in f g; do
            "$host" -pthread main.o "user.$user.o" "lib.$side.o" -o run
            ./run
        done
    done
done
echo 'native module local static and TLS tests passed'
