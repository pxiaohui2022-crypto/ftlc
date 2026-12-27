#!/bin/sh
# Run after both the native inline TLS and GNU vector ABI changes.
set -eu
ulimit -c 0
c=$(realpath "$1")
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
cd "$d"
cat >data.hpp <<'EOF'
#include <vector>
namespace sample {
struct Data { std::vector<double> x; int n = 5; };
inline Data& scratch() { thread_local Data data; return data; }
}
extern "C" double* NAME(double value, int expect) {
    auto& data = sample::scratch();
    if (data.n != 5+expect || data.x.size() != (unsigned long)expect) return nullptr;
    ++data.n;
    data.x.push_back(value);
    return data.x.data();
}
EOF
cat >host.cpp <<'EOF'
#include <cassert>
#include <thread>
extern "C" double *one(double, int), *two(double, int);
void work(int k) {
    for (int j = 0; j < 31; ++j) {
        double* p = ((k+j) % 2 ? one : two)(j+k+1, j);
        assert(p && p[0] == k+1 && p[j] == j+k+1);
    }
}
int main() {
    std::thread workers[4];
    for (int i = 0; i < 4; ++i) workers[i] = std::thread(work, i);
    for (auto& worker : workers) worker.join();
}
EOF
g++ -pthread -c host.cpp -o host.o
for opt in -O0 -O3; do
    for src in one two; do
        printf '#define NAME %s\n#include "data.hpp"\n' "$src" >"$src.cpp"
        g++ "$opt" -fPIC -std=c++23 -c "$src.cpp" -o "$src.g.o"
        "$c" --native-link -std=c++23 -fnative-cxx -fgnu-vector-abi "$opt" -c "$src.cpp" -o "$src.f.o"
    done
    for x in f g; do
        for y in g f; do
            g++ -pthread host.o "one.$x.o" "two.$y.o" -o direct
            ./direct
            g++ -shared -Wl,-z,defs,-z,text "one.$x.o" -o libfirst.so
            g++ -shared -Wl,-z,defs,-z,text "two.$y.o" -o libsecond.so
            g++ -pthread host.o -L. -lfirst -lsecond '-Wl,-rpath,$ORIGIN' -o linked
            ./linked
        done
    done
done
echo 'native inline TLS and GNU vector tests passed'
