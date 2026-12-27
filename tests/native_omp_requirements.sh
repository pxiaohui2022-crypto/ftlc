#!/bin/sh
# The default order affects unqualified atomics, not explicit clauses.
# Declared target storage persists across distinct initial-device regions.
set -eu
c=$(realpath "$1")
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
cd "$d"
export OMP_TARGET_OFFLOAD=DISABLED OMP_DYNAMIC=false OMP_NUM_THREADS=3
cat >shared.c <<'EOF'
#pragma omp requires atomic_default_mem_order(seq_cst), dynamic_allocators
#pragma omp requires unified_address unified_shared_memory
#pragma omp begin declare target device_type(any)
int x=1, y=2;
static int increment(int i) {return i+1;}
#pragma omp end declare target
int z=3, t=0;
_Pragma("omp declare target link(z) enter(t)")
void save(int value) {
    #pragma omp atomic write
    x=value;
}
void normal(int value) {
    #pragma omp atomic write relaxed
    y=value;
}
int main(void) {
    save(4);
    normal(9);
    #pragma omp target defaultmap(none)
    { t=increment(x)+y+z; z+=3; }
    #pragma omp target defaultmap(none)
    { x=t*z; }
    if (t!=17 || x!=102 || z!=6 || y!=9) return 1;
    #pragma omp parallel for
    for (int i=0;i<255;++i) {
        #pragma omp atomic update
        y+=i;
    }
    int v;
    #pragma omp atomic read
    v=y;
    return v!=9+254*255/2;
}
EOF
cp shared.c shared.cpp
for opt in -O0 -O3; do
    for suffix in c cpp; do
        "$c" -fopenmp "$opt" shared.$suffix -o shared
        ./shared
    done
done
"$c" -std=c17 -fopenmp -O3 -c shared.c -o order.o
# A zero symbol size lets tools attribute adjacent outlined code to normal.
readelf -Ws order.o | awk '$4=="FUNC" && ($8=="save" || $8=="normal") && $3>0 {n++} END{exit n!=2}'
objdump -d --disassemble=save order.o >save
objdump -d --disassemble=normal order.o >normal
grep -Eq 'xchg.*\(|mfence' save
if grep -Eq 'xchg.*\(|mfence' normal; then exit 1; fi
cat >names.cpp <<'EOF'
namespace grid {
    #pragma omp requires atomic_default_mem_order(acq_rel)
    int item=2;
    int inc(int v){return v+1;}
}
#pragma omp declare target (grid::item,grid::inc)
#pragma omp declare target enter(grid::inc) indirect(true)
int main() {
    int out=0;
    #pragma omp target defaultmap(none)
    {
        #pragma omp atomic write
        grid::item=grid::inc(3);
    }
    #pragma omp atomic read
    out=grid::item;
    return out!=4;
}
EOF
"$c" -std=c++23 -fopenmp -O3 names.cpp -o names
./names
reject() {
    printf '%s\n' "$1" >bad.cpp
    rc=0
    "$c" -std=c++23 -fopenmp -c bad.cpp -o bad.o >err 2>&1 || rc=$?
    test "$rc" = 1 && grep -q 'OpenMP' err || { cat bad.cpp err; exit 1; }
}
reject '#pragma omp requires atomic_default_mem_order(acquire)'
reject '#pragma omp requires atomic_default_mem_order(seq_cst)
#pragma omp requires atomic_default_mem_order(relaxed)'
reject 'int x; void f(){
#pragma omp atomic
x++;
}
#pragma omp requires atomic_default_mem_order(seq_cst)'
reject 'int x;
#pragma omp declare target (x)
#pragma omp requires unified_shared_memory'
reject 'void f(){
#pragma omp requires dynamic_allocators
}'
reject '#pragma omp declare target
int x;'
reject '#pragma omp end declare target'
reject 'int x;
#pragma omp declare target to(x) link(x)'
reject 'int x;
#pragma omp declare target enter(x)
#pragma omp declare target link(x)'
reject 'int f();
#pragma omp declare target link(f)'
reject 'thread_local int x;
#pragma omp declare target (x)'
reject 'void f(){int x;
#pragma omp declare target (x)
}'
reject 'void f(); void f(int);
#pragma omp declare target (f)'
reject 'int x;
#pragma omp declare target link(x) device_type(nohost)'
reject 'int x;
#pragma omp declare target enter(x) device_type(host) indirect'
echo 'native OpenMP requires and declare target tests passed'
