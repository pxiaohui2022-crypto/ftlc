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

cat >teams.c <<'EOF'
#include <omp.h>
int main(void) {
    omp_set_dynamic(0);
    omp_set_max_active_levels(3);
    int orig=omp_get_max_threads();
    int n=2,calls=0,outer=0,inner=0,leaves=0;
    #pragma omp parallel num_threads(strict:(++calls,n),3,2) default(none) \
        shared(outer,inner,leaves) safesync(omp_curr_progress_width)
    {
        if (omp_get_num_threads()!=2 || omp_get_max_threads()!=3) __builtin_abort();
        #pragma omp atomic
        ++outer;
        #pragma omp parallel default(none) shared(inner,leaves) safesync
        {
            if (omp_get_num_threads()!=3 || omp_get_max_threads()!=2) __builtin_abort();
            #pragma omp atomic
            ++inner;
            #pragma omp parallel
            {
                if (omp_get_num_threads()!=2 || omp_curr_progress_width!=1) __builtin_abort();
                #pragma omp atomic
                ++leaves;
            }
        }
        if (omp_get_max_threads()!=3) __builtin_abort();
    }
    if (calls!=1 || outer!=2 || inner!=6 || leaves!=12 || omp_get_max_threads()!=orig) return 1;
    int x=0;
    #pragma omp parallel for num_threads(parallel,strict:n) reduction(+:x) message("unexpected") severity(warning)
    for(int i=0;i<17;++i) x+=omp_get_num_threads();
    return x!=34;
}
EOF
cat >short.c <<'EOF'
#include <omp.h>
int main(void) {
    int actual=0;
    #pragma omp parallel num_threads(strict:5) message("team size mismatch") severity(SEV) reduction(+:actual)
    { ++actual; }
    return actual!=2;
}
EOF
for lang in c cpp; do
    for opt in -O0 -O3; do
        cp teams.c src."$lang"
        "$c" -fopenmp "$opt" src."$lang" -o run
        OMP_THREAD_LIMIT=32 ./run 2>err || { cat err; exit 1; }
        if grep -q unexpected err; then exit 1; fi
        cp short.c src."$lang"
        for k in warning fatal; do
            "$c" -fopenmp "$opt" -DSEV="$k" src."$lang" -o short
            rc=0
            OMP_THREAD_LIMIT=2 timeout 5s ./short 2>err || rc=$?
            if [ "$k" = fatal ]; then test "$rc" = 1; else test "$rc" = 0; fi
            test "$(grep -c 'team size mismatch' err)" = 1 || { cat err; exit 1; }
        done
    done
done
bad() {
    printf '%b\n' "$1" >bad.cpp
    rc=0
    "$c" -std=c++23 -fopenmp -c bad.cpp -o bad.o >err 2>&1 || rc=$?
    test "$rc" = 1 && grep -Eq "$2" err || { cat bad.cpp err; exit 1; }
}
bad 'void f(){\n#pragma omp parallel num_threads(strict:0)\n{}}' 'positive OpenMP'
bad 'void f(){\n#pragma omp parallel num_threads(2,)\n{}}' 'empty OpenMP'
bad 'void f(){\n#pragma omp parallel severity(unknown)\n{}}' 'severity'
bad 'void f(){\n#pragma omp parallel safesync(0)\n{}}' 'safesync'
bad 'void f(int n){\n#pragma omp parallel safesync(n)\n{}}' 'constant'
bad 'void f(){\n#pragma omp parallel num_threads(strict:1.25)\n{}}' 'integral OpenMP'
