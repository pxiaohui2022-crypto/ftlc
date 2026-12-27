#!/bin/sh
set -eu
c=$(realpath "$1")
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
cd "$d"
cat > alloc.cpp <<'EOF'
#include <malloc.h>
#include <cstdlib>
#include <cstddef>
static_assert(sizeof(struct mallinfo2)==10*sizeof(size_t));
static_assert(offsetof(struct mallinfo2,uordblks)==7*sizeof(size_t));
extern "C" struct mallinfo2 snapshot() { return mallinfo2(); }
extern "C" void* resize(void* p, size_t n) { return realloc(p,n); }
extern "C" void* zeroed(size_t n) { return calloc(n,2); }
extern "C" void dispose(void* p) { free(p); }
EOF
cat > plain.c <<'EOF'
#include <stdlib.h>
#include <malloc.h>
void* create(size_t n){return malloc(n);}
void* line(void){return aligned_alloc(64,256);}
size_t usable(void* p){return malloc_usable_size(p);}
size_t mapped(void){return mallinfo2().hblkhd;}
EOF
cat > host.c <<'EOF'
#include <malloc.h>
#include <stdint.h>
#include <string.h>
void *create(size_t), *line(void), *resize(void*, size_t), *zeroed(size_t);
size_t usable(void*);
size_t mapped(void);
void dispose(void*);
struct mallinfo2 snapshot(void);
int main(void) {
    unsigned char *s = create(99);
    if (!s || usable(s)<99 || usable(s)!=malloc_usable_size(s)) return 1;
    memset(s,42,99);
    s = realloc(s, 256);
    if (!s || s[98]!=42) return 2;
    dispose(s);
    s = zeroed(80);
    if (!s) return 3;
    for (int i=0;i<160;++i) if (s[i]) return 4;
    free(s);
    s = line();
    if (!s || (uintptr_t)s%64 || usable(s)<256) return 5;
    free(s);
    s = malloc(72);
    if (!s) return 6;
    s[71]=31;
    s = resize(s,1024);
    if(!s || s[71]!=31) return 7;
    free(s);
    struct mallinfo2 a = snapshot(), b = mallinfo2();
    if (memcmp(&a,&b,sizeof(a)) || mapped()!=b.hblkhd) return 8;
}
EOF
for opt in -O0 -O3; do
    "$c" --native-object -std=c++23 "$opt" -c alloc.cpp -o alloc.o
    "$c" --native-object -std=c17 "$opt" -c plain.c -o plain.o
    nm -u alloc.o | grep -q ' U mallinfo2$'
    "${CC:-cc}" -shared -Wl,-z,defs,-z,text alloc.o plain.o -o liballoc.so
    "${CC:-cc}" "$opt" host.c -L. -lalloc '-Wl,-rpath,$ORIGIN' -o check
    ./check
done
echo 'native allocator tests passed'
