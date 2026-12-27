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

cat >rank.c <<'EOF'
#include <omp.h>
int first(int v) { return v+10; }
int second(int v) { return v+20; }
int third(int v) { return v+30; }
#pragma omp declare variant(first) match(construct={parallel})
#pragma omp declare variant(second) match(construct={parallel,for})
#pragma omp declare variant(third) match(construct={dispatch})
int call(int x) { return x; }
int location(void) { return omp_get_default_device(); }
int main(void) {
    int a=0, b=0, t=0, start=omp_get_default_device(), dev=-1;
    #pragma omp parallel num_threads(3) reduction(+:a,b)
    {
        a += call(1);
        #pragma omp for
        for(int i=0;i<10;++i) b+=call(i);
    }
    if(a!=33 || b!=245) return 1;
    #pragma omp dispatch
    t=call(1);
    if(t!=31) return 2;
    #pragma omp dispatch novariants(1)
    t=call(1);
    if(t!=1) return 3;
    #pragma omp dispatch nocontext(1)
    t=call(2);
    if(t!=2) return 4;
    #pragma omp dispatch device(7)
    dev=location();
    if(dev!=7 || omp_get_default_device()!=start) return 5;
    return call(2)!=2;
}
EOF
cat >context.cpp <<'EOF'
#include <omp.h>
static int state=17;
int fast(int x){return x+4;}
int fast(double x){return 999;}
#pragma omp declare variant(fast) match(user={condition(score(88): v>1 && state==17)})
int test(int v){return v-2;}
long test(long v){return v+1;}
int base(int q){return q+1;}
#pragma omp begin declare variant match(construct={parallel})
int base(int v){return v+2;}
#pragma omp end declare variant
int f(){return 33;}
#pragma omp declare variant(f) match(construct={parallel})
int g(){return 6;}
int other(){return 7;}
#pragma omp declare variant(other) match(construct={dispatch})
int inside(){return 1;}
int outer(int x){return x+5;}
#pragma omp declare variant(outer) match(construct={dispatch})
int nested(int x){return x;}
int main(){
    int i=3, j=test(i++);
    if(i!=4 || j!=7) return 1;
    int k=7; state=9;
    if(test(k++)!=5 || k!=8) return 2;
    state=17;
    if(test(8L)!=9L)return 3;
    int (*fp)(int)=test;
    if(fp(3)!=1)return 4;
    int a=0,b=0;
    #pragma omp parallel num_threads(3) reduction(+:a,b)
    {
        a+=base(1);
        #pragma omp for
        for(int x=0;x<4;++x)b+=g();
    }
    if(a!=9||b!=132)return 5;
    int inner=0;
    #pragma omp parallel num_threads(1) shared(inner)
    {
        #pragma omp target map(from:inner)
        inner=g();
    }
    if(inner!=6)return 6;
    #pragma omp dispatch
    inner=nested(inside());
    return inner!=6;
}
EOF
cat >provider.cppm <<'EOF'
export module alternatives;
export int many(int v) { return v+7; }
#pragma omp declare variant(many) match(construct={parallel})
export int score(int v) { return v; }
EOF
cat >consumer.cpp <<'EOF'
import alternatives;
int main(){
    int n=0;
    #pragma omp parallel num_threads(3) reduction(+:n)
    n+=score(2);
    return n!=27 || score(2)!=2;
}
EOF
cp rank.c rank.cpp
for opt in -O0 -O3; do
    "$cc" -std=c17 -fopenmp "$opt" rank.c -o ref
    ./ref
    for f in rank.c rank.cpp context.cpp; do
        "$c" -fopenmp "$opt" "$f" -o choice
        ./choice
    done
    "$c" -std=c++26 -fopenmp -fmodules "$opt" -c provider.cppm -o provider.o
    "$c" -std=c++26 -fopenmp -fmodules "$opt" consumer.cpp provider.o -o user
    ./user
done
bad() {
    printf '%b\n' "$1" >bad.cpp
    rc=0
    "$c" -std=c++23 -fopenmp -c bad.cpp -o bad.o >err 2>&1 || rc=$?
    test "$rc" = 1 && grep -Eq "$2" err || { cat bad.cpp err; exit 1; }
}
bad 'int alt();\n#pragma omp declare variant(alt) match(construct={parallel})\nint f(int x);' 'incompatible OpenMP'
bad 'int alt(int);\n#pragma omp declare variant(alt) match(construct={parallel}) adjust_args(need_device_ptr:p)\nint f(int p);' 'requires a dispatch'
bad 'int alt(int);\n#pragma omp declare variant(alt) match(construct={dispatch}) adjust_args(need_device_ptr:p)\nint f(int p);' 'requires a pointer'
bad '#pragma omp begin declare variant match(construct={parallel})\nint f(){return 1;}' 'missing OpenMP end'
bad 'int f(); void use(){\n#pragma omp dispatch\nint x=f();}' 'OpenMP dispatch'
bad 'int f(); void use(){\n#pragma omp dispatch\n1+f();}' 'OpenMP dispatch'
bad 'void use(int (*p)()){\n#pragma omp dispatch\np();}' 'OpenMP dispatch'
