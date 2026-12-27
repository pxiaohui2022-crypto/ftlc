#!/bin/sh
# Probe the compiler-generated worker itself. The launcher catches any
# exception that crosses that boundary, independently of libgomp policy.
set -eu
export LC_ALL=C OMP_DYNAMIC=FALSE OMP_TARGET_OFFLOAD=DISABLED
c=$(realpath "$1")
host=${CXX:-g++}
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
cd "$d"
cat >worker.cpp <<'EOF'
extern "C" int event(int);
struct Base { virtual int run(int)=0; };
struct Work:Base {int run(int i) override {return event(i);}};
extern "C" void launch(int which) {
    Work w;
    Base* p=&w;
    if (which) {
        #pragma omp parallel
        {p->run(1);}
    } else {
        #pragma omp parallel
        {p->run(0);}
    }
}
EOF
cat >gate.cpp <<'EOF'
#include <cstdlib>
#include <exception>
extern "C" void launch(int);
static int expected;
extern "C" int event(int i){if(i!=expected)std::_Exit(81);throw 42;}
extern "C" void external(){throw 42;}
extern "C" void GOMP_parallel(void (*fn)(void*),void* data,unsigned,unsigned){
    try {fn(data);}
    catch (...) {std::_Exit(82);}
    std::_Exit(83);
}
int main(int argc,char**){
    expected=argc>1;
    std::set_terminate([]{std::_Exit(87);});
    launch(expected);
    return 84;
}
EOF
cat >ordinary.c <<'EOF'
#ifdef __cplusplus
extern "C" {
#endif
extern void external(void);
void launch(int which){
    (void)which;
    #pragma omp parallel
    {external();}
}
#ifdef __cplusplus
}
#endif
EOF
cp ordinary.c ordinary.cpp
cat >safe.cpp <<'EOF'
#include <omp.h>
struct Base {virtual int value()const=0;virtual ~Base(){}};
struct Work:Base {
    int* x;
    Work(int* p):x(p){}
    int value()const override{return 42;}
    ~Work()override{*x+=7;}
};
int main(){
    int total=0;
    #pragma omp parallel reduction(+:total)
    {
        int x=0;
        Base* p=new Work(&x);
        int i=p->value();
        delete p;
        total+=i+x;
    }
    return total!=49*omp_get_max_threads();
}
EOF
for opt in -O0 -O3; do
    for file in ordinary.c ordinary.cpp; do
        "$c" -fopenmp "$opt" -c "$file" -o ordinary.o
        "$host" gate.cpp ordinary.o -o gate
        rc=0
        ./gate || rc=$?
        test "$rc" -eq 87 || { echo "exception from $file crossed a worker boundary ($rc)" >&2; exit 1; }
    done
    for abi in --native-link -fnative-cxx; do
        "$c" -std=c++23 -fopenmp "$abi" "$opt" -c worker.cpp -o worker.o
        "$host" gate.cpp worker.o -o gate
        for arg in '' extra; do
            rc=0
            ./gate $arg || rc=$?
            test "$rc" -eq 87 || { echo "unexpected callback exit $rc" >&2; exit 1; }
        done
    done
    "$c" -std=c++23 -fopenmp -fnative-cxx "$opt" safe.cpp -o run
    for threads in 1 4; do OMP_NUM_THREADS=$threads ./run; done
done
echo 'native OpenMP virtual worker tests passed'
