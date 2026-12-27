#!/bin/sh
set -eu
ulimit -c 0
c=$(realpath "$1")
cc=${CC:-gcc}
cxx=${CXX:-g++}
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
cd "$d"
export OMP_TARGET_OFFLOAD=DISABLED OMP_NUM_THREADS=3 OMP_DYNAMIC=false OMP_WAIT_POLICY=passive

cat >decl.c <<'EOF'
#include <omp.h>
#ifdef __cplusplus
#if !__has_cpp_attribute(omp::decl)
#error missing decl attribute
#endif
#define ENTER [[using omp: decl(declare target,enter)]]
#else
#if !__has_c_attribute(omp::decl)
#error missing decl attribute
#endif
#define ENTER [[omp::decl(declare_target, enter)]]
#endif
ENTER int a=1, b=2;
[[omp::decl(declare target,local)]] static int c=3;
int unchanged=4;
int local=5;
#pragma omp declare_target local(local)
#pragma omp begin declare_target device_type(any)
int region=6;
#pragma omp end declare target
[[omp::decl(declare_target)]]
void bump(void) { ++a; }
#pragma omp declare target
int read_region(void) { return region; }
int main(void) {
    #pragma omp target
    { bump(); b+=2; c+=3; unchanged+=4; local+=9; region+=5; }
    if(a!=2 || b!=4 || c!=6 || unchanged!=4 || local!=14 || read_region()!=11) return 1;
    int t=0;
    local=27;
    #pragma omp target map(from:t)
    t=local;
    return t!=27;
}
EOF
cat >data.c <<'EOF'
#include <omp.h>
int main(void) {
    int x=0,ready=0,token=0,p=0,problems=0;
    #pragma omp parallel num_threads(3)
    #pragma omp single
    {
        #pragma omp task depend(out:token) shared(ready)
        ready=17;
        #pragma omp target_data map(tofrom:x) depend(in:token) if(target_data:1)
        {
            if(ready!=17) ++problems;
            #pragma omp target map(tofrom:x) nowait
            x+=2;
        }
        if(x!=2) ++problems;
        #pragma omp target data map(tofrom:x) nogroup
        {
            #pragma omp target map(tofrom:x) nowait
            x+=3;
        }
        #pragma omp taskwait
        if(x!=5) ++problems;
        #pragma omp target_data map(tofrom:x) nowait(++p>2)
        {
            #pragma omp task shared(x)
            x+=4;
        }
        if(x!=9 || p!=1) ++problems;
    }
    #pragma omp target_enter_data map(to:x)
    #pragma omp target_update to(x) if(target_update:1)
    #pragma omp target_exit_data map(from:x)
    return problems || x!=9;
}
EOF
for f in decl data; do
    cp "$f.c" "$f.cpp"
    for opt in -O0 -O3; do
        for lang in c cpp; do
            "$c" -fopenmp "$opt" "$f.$lang" -o run
            timeout 5s ./run
        done
    done
done
bad() {
    printf '%b\n' "$1" >bad.cpp
    rc=0
    "$c" -std=c++23 -fopenmp -c bad.cpp -o bad.o >err 2>&1 || rc=$?
    test "$rc" = 1 && grep -Eq "$2" err || { cat bad.cpp err; exit 1; }
}
bad 'int a;\n#pragma omp declare_target local(a)\n#pragma omp declare target enter(a)' 'conflicting OpenMP'
bad 'int a;\n#pragma omp declare_target link(a)\n#pragma omp declare target local(a)' 'conflicting OpenMP'
bad 'void f();\n#pragma omp declare_target local(f)' 'require variables'
bad '[[omp::decl(declare_target, local)]] void f();' 'require variables'
bad '[[omp::decl(declare_target, enter(a))]] int a;' 'without a list'
bad '[[omp::decl(declare_target, enter, link)]] int a;' 'one storage clause'
bad '[[omp::decl(declare_target, link, device_type(nohost))]] int a;' 'link conflicts'
bad '[[omp::decl(declare_target)]] thread_local int a;' 'static storage'
bad '[[omp::decl(declare_target)]] struct X{};' 'expected a variable'
bad 'int a; void f(){\n#pragma omp target_data nogroup nogroup map(a)\n{}}' 'OpenMP'
