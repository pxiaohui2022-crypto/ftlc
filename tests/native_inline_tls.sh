#!/bin/sh
# Check Itanium local names, ELF COMDAT and uniqueness between RTLD_LOCAL DSOs.
set -eu
ulimit -c 0
c=$(realpath "$1")
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
cd "$d"
cat >common.hpp <<'EOF'
extern "C" int ticket();
extern "C" void report(int);
namespace sample {
struct Record { int n = 11; ~Record() { report(n); } };
inline Record& state() { thread_local Record record; return record; }
inline int& next() { static thread_local int n = ticket(); return n; }
inline int& over(int) { thread_local int n; return n; }
inline int& over(double) { thread_local int n = 8; return n; }
inline int& branch(bool b) {
    if (b) { thread_local int v = 5; return v; }
    else { thread_local int v = 6; return v; }
}
static inline int& local() { thread_local int value = 2; return value; }
}
extern "C" void NAME(int** out) {
    out[0] = &sample::state().n;
    out[1] = &sample::next();
    out[2] = &sample::over(0);
    out[3] = &sample::over(0.);
    out[4] = &sample::branch(true);
    out[5] = &sample::branch(false);
    out[6] = &sample::local();
}
EOF
cat >support.cpp <<'EOF'
#include <atomic>
std::atomic<int> starts, stops, sum;
extern "C" int ticket() { ++starts; return 31; }
extern "C" void report(int v) { ++stops; sum += v; }
extern "C" bool complete() { return starts == 4 && stops == 4 && sum == 50; }
EOF
cat >host.cpp <<'EOF'
#include <cassert>
#include <dlfcn.h>
#include <pthread.h>
extern "C" void left(int**), right(int**);
extern "C" bool complete();
using access_fn = void (*)(int**);
access_fn a, b;
pthread_barrier_t barrier;
int* addresses[4][7];
void* worker(void* arg) {
    int k = *(int*)arg;
    int** first = addresses[k];
    int* second[7];
    int initial[] = {11, 31, 0, 8, 5, 6, 2};
    (k % 2 ? a : b)(first);
    pthread_barrier_wait(&barrier);
    for (int i = 0; i < 7; ++i) {
        for (int t = 0; t < 4; ++t) if (t != k) assert(first[i] != addresses[t][i]);
        assert(*first[i] == initial[i]);
        *first[i] += k;
    }
    (k % 2 ? b : a)(second);
    for (int i = 0; i < 6; ++i) {
        assert(first[i] == second[i]);
        assert(*second[i] == initial[i] + k);
    }
    assert(first[6] != second[6] && *second[6] == 2);
    pthread_barrier_wait(&barrier);
    return nullptr;
}
int main() {
#ifdef LATE
    void *l = dlopen("./left.so", RTLD_LOCAL | RTLD_NOW);
    void *r = dlopen("./right.so", RTLD_LOCAL | RTLD_NOW);
    assert(l && r);
    a = (access_fn)dlsym(l, "left");
    b = (access_fn)dlsym(r, "right");
    assert(a && b);
#else
    a = left;
    b = right;
#endif
    pthread_t thread[4];
    int ids[] = {0, 1, 2, 3};
    assert(!pthread_barrier_init(&barrier, nullptr, 4));
    for (int i : ids) assert(!pthread_create(thread+i, nullptr, worker, ids+i));
    for (auto t : thread) assert(!pthread_join(t, nullptr));
    assert(complete());
#ifdef LATE
    dlclose(r);
    dlclose(l);
#endif
}
EOF
g++ -O2 -fPIC -shared support.cpp -o libsupport.so
g++ -O2 -pthread -c host.cpp -o host.o
g++ -O2 -pthread -DLATE host.cpp -L. -lsupport '-Wl,-rpath,$ORIGIN' -ldl -o late
for opt in -O0 -O3; do
    for side in left right; do
        printf '#define NAME %s\n#include "common.hpp"\n' "$side" >"$side.cpp"
        g++ "$opt" -fPIC -c "$side.cpp" -o "$side.g.o"
        "$c" --native-object "$opt" -c "$side.cpp" -o "$side.f.o"
    done
    for obj in left.g.o left.f.o; do
        readelf -sW "$obj" | awk '$4 == "TLS" && $5 == "UNIQUE" {print $8}' | sort >"$obj.names"
    done
    test "$(wc -l <left.f.o.names)" -eq 8
    cmp left.g.o.names left.f.o.names
    readelf -gW left.f.o | grep -q 'COMDAT.*_ZZN6sample5stateEvE6record'
    readelf -rW left.f.o | grep -q 'R_X86_64_TLSGD .*_ZGVZN6sample5stateEvE6record'
    readelf -rW left.f.o | grep -q 'R_X86_64_PLT32 .*__cxa_thread_atexit_impl'
    for l in f g; do
        for r in f g; do
            g++ -pthread host.o "left.$l.o" "right.$r.o" -L. -lsupport '-Wl,-rpath,$ORIGIN' -o direct
            ./direct
            g++ -shared -Wl,-z,defs,-z,text "left.$l.o" -L. -lsupport '-Wl,-rpath,$ORIGIN' -o left.so
            g++ -shared -Wl,-z,defs,-z,text "right.$r.o" -L. -lsupport '-Wl,-rpath,$ORIGIN' -o right.so
            ./late
        done
    done
done
cat >bad.cpp <<'EOF'
#include <vector>
struct Data { std::vector<int> values; };
inline Data& entry() { thread_local Data data; return data; }
extern "C" void* ref() { return &entry(); }
EOF
if "$c" --native-object -O3 bad.cpp -o bad.o 2>err; then exit 1; fi
grep -q 'incompatible container layout in inline TLS' err
echo 'native inline TLS tests passed'
