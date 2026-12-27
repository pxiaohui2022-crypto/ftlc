#!/bin/sh
# Linux x86-64 ELF TLS. A late-loaded DSO cannot assume a static TLS slot.
set -eu
c=$(realpath "$1")
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
cd "$d"
cat >owner.c <<'EOF'
_Thread_local int count = 3;
_Thread_local double factor = 1.25;
_Alignas(128) _Thread_local int slots[32768];
static _Thread_local int hidden = 5;
int *tls_address(void) { return &count; }
int tls_advance(int n) { count += n; return count + ++hidden; }
EOF
cat >user.c <<'EOF'
extern _Thread_local int count;
extern _Thread_local double factor;
int *tls_address(void);
int tls_advance(int);
int *tls_step(int id, int round) {
    extern _Thread_local int slots[];
    if (tls_address() != &count || ((unsigned long)slots & 127)) return 0;
    if (count != 3 + id * round || slots[32767] != id * round || factor != 1.25 + round) return 0;
    if (tls_advance(id) != 3 + id * (round + 1) + 6 + round) return 0;
    slots[32767] += id;
    factor += 1;
    return &count;
}
EOF
cat >host.c <<'EOF'
#include <dlfcn.h>
#include <pthread.h>
#include <stdio.h>
#include <stdlib.h>
enum { N = 4 };
static pthread_barrier_t barrier;
static int *addresses[N];
#ifdef LATE
static int *(*tls_step)(int,int);
#else
int *tls_step(int,int);
#endif
static void *worker(void *arg) {
    int k = *(int*)arg;
    pthread_barrier_wait(&barrier);
    pthread_barrier_wait(&barrier);
    addresses[k] = tls_step(k+1, 0);
    pthread_barrier_wait(&barrier);
    for (int j = 0; j < N; ++j)
        if (!addresses[k] || (j != k && addresses[k] == addresses[j])) abort();
    for (int r = 1; r < 100; ++r)
        if (tls_step(k+1, r) != addresses[k]) abort();
    if (*addresses[k] != 3 + 100 * (k+1)) abort();
    pthread_barrier_wait(&barrier);
    return NULL;
}
int main(void) {
    pthread_t threads[N];
    int ids[N];
    if (pthread_barrier_init(&barrier, NULL, N+1)) return 1;
    for (int k = 0; k < N; ++k) {
        ids[k] = k;
        if (pthread_create(&threads[k], NULL, worker, &ids[k])) return 2;
    }
    pthread_barrier_wait(&barrier);
#ifdef LATE
    void *lib = dlopen("./libstep.so", RTLD_NOW);
    if (!lib || !(tls_step = dlsym(lib,"tls_step"))) { puts(dlerror()); return 3; }
#endif
    for (int r = 0; r < 3; ++r) pthread_barrier_wait(&barrier);
    for (int k = 0; k < N; ++k) if (pthread_join(threads[k], NULL)) return 4;
    int *p = tls_step(7, 0);
    if (!p || *p != 10) return 5;
#ifdef LATE
    dlclose(lib);
#endif
    return 0;
}
EOF
cat >data.cpp <<'EOF'
namespace ns { thread_local int value = 11; }
extern "C" int tick() { thread_local int delta = 3; return ns::value += ++delta; }
EOF
cat >check.cpp <<'EOF'
namespace ns { extern constinit thread_local int value; }
extern "C" int tick();
int main() {
    if (ns::value != 11 || tick() != 15) return 1;
    ns::value = 23;
    return tick() != 28 || ns::value != 28;
}
EOF
cc -pthread -DLATE host.c -ldl -o late
cc -pthread -c host.c -o host.o
for opt in -O0 -O3; do
    for f in owner user; do
        cc -fPIC "$opt" -c "$f.c" -o "$f.g.o"
        "$c" --native-object "$opt" -c "$f.c" -o "$f.f.o"
    done
    readelf -SW owner.f.o | grep -q '\.tdata .*PROGBITS .*WAT'
    readelf -SW owner.f.o | grep -q '\.tbss .*NOBITS .*WAT'
    test "$(wc -c < owner.f.o)" -lt 65536
    readelf -sW owner.f.o | grep -q 'TLS *LOCAL .*hidden$'
    readelf -sW owner.f.o | grep -q 'TLS *GLOBAL .*count$'
    readelf -sW user.f.o | grep -q 'TLS *GLOBAL .*UND count$'
    readelf -rW user.f.o | grep -q 'R_X86_64_TLSGD .*count'
    readelf -rW user.f.o | grep -q 'R_X86_64_PLT32 .*__tls_get_addr'
    for a in g f; do
        "$c" --native-link -shared -Wl,-z,defs,-z,text "owner.$a.o" -o libowner.so
        readelf -lW libowner.so | grep -q ' TLS '
        for b in g f; do
            cc -pthread host.o "owner.$a.o" "user.$b.o" -o direct
            ./direct
            "$c" --native-link -shared -Wl,-z,defs,-z,text "user.$b.o" -L. -lowner '-Wl,-rpath,$ORIGIN' -o libstep.so
            ./late
        done
    done
    for f in data check; do
        g++ -std=c++20 -fPIC "$opt" -c "$f.cpp" -o "$f.g.o"
        "$c" --native-link -std=c++20 "$opt" -c "$f.cpp" -o "$f.f.o"
    done
    g++ data.f.o check.g.o -o one
    g++ data.g.o check.f.o -o two
    ./one
    ./two
done
reject() {
    printf '%s\n' "$1" > bad.cpp
    if "$c" --native-object bad.cpp -o bad.o 2>err; then exit 1; fi
    grep -q TLS err
}
reject 'int init(); thread_local int n=init();'
reject 'extern "C" int init(); extern "C" int f(){thread_local int n=init(); return ++n;}'
reject 'extern thread_local int n; extern "C" int f(){return ++n;}'
reject 'thread_local int n; extern int n;'
reject 'int x; thread_local int *p=&x;'
reject 'thread_local int n __attribute__((section(".other")));'
reject 'struct X { ~X(); }; thread_local X x;'
reject 'template<class T> T f(){thread_local T x=1; return ++x;} extern "C" int call(){return f<int>();}'
reject 'struct X {static thread_local int n;}; thread_local int X::n=2;'
reject 'template<class T> thread_local T n=1; extern "C" int f(){return ++n<int>;}'
if "$c" --native-link -shared -Wl,-z,defs user.f.o -o missing.so 2>err; then exit 1; fi
grep -q count err
echo 'native TLS tests passed'
