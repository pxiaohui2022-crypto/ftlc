#!/bin/sh
set -eu
c=$(realpath "$1")
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
cd "$d"
export OMP_DYNAMIC=false OMP_NUM_THREADS=4 OMP_THREAD_LIMIT=4 FTLC_NOCACHE=1
host=${CXX:-g++}
cc=${CC:-gcc}
cat > scwork.cpp <<'EOF'
#include <omp.h>
int main(void) {
    int sums[4]={0}, seed=5, vals[4]={0}, chosen=0, sum=3;
    #pragma omp parallel num_threads(4) default(none) shared(seed,vals,sums,chosen,sum)
    {
        int t=omp_get_thread_num();
        #pragma omp scope firstprivate(seed) reduction(+:sum,sums)
        {
            seed+=t;
            sums[t]+=seed;
            sum+=seed;
            int v=t;
            #pragma omp single copyprivate(v)
            { v=7; }
            #pragma omp scope private(v) nowait
            { v=t+1; vals[t]=v; }
            vals[t]+=v;
        }
        if(sum!=29) vals[t]=-1;
        #pragma omp taskgroup
        {
            #pragma omp single
            { chosen++; }
            #pragma omp barrier
        }
        #pragma omp critical(guard)
        {
            #pragma omp masked filter(2)
            {
                #pragma omp masked filter(t)
                { chosen+=t; }
            }
        }
    }
    if(sum!=29 || chosen!=3 || seed!=5) return 1;
    for(int i=0;i<4;++i) if(vals[i]!=8+i || sums[i]!=5+i) return 2;
    return 0;
}
EOF
cat > scnow.cpp <<'EOF'
#include <omp.h>
int main(void) {
    int ack=0, ok=0, sum=11;
    #pragma omp parallel num_threads(2) default(none) shared(ack,ok,sum)
    {
        int tid=omp_get_thread_num();
        #pragma omp scope reduction(+:sum) nowait
        {
            sum+=tid+1;
            if(!tid) {
                double until=omp_get_wtime()+3;
                while(!__atomic_load_n(&ack,2) && omp_get_wtime()<until) {}
                ok=__atomic_load_n(&ack,2);
            }
        }
        if(tid) __atomic_store_n(&ack,1,3);
    }
    if(!ok || sum!=14) return 3;
    return 0;
}
EOF
cat > scsections.cpp <<'EOF'
#include <omp.h>
int main(void) {
    int a[6]={0}, n=5, last=17, sum=11;
    #pragma omp parallel sections num_threads(4) default(none) shared(a) firstprivate(n,last) lastprivate(last) reduction(+:sum)
    {
        a[0]=omp_get_thread_num();
        a[1]=omp_get_thread_num();
        sum+=n;
        #pragma omp section
        { a[2]=omp_get_thread_num(); }
        a[3]=omp_get_thread_num();
        sum+=n;
        #pragma omp section
        a[4]=omp_get_thread_num();
        a[5]=omp_get_thread_num();
        last=42;
        sum+=n;
    }
    if(sum!=26 || n!=5 || last!=42) return 4;
    for(int i=0;i<6;i+=2) if(a[i]!=a[i+1]) return 5;
    #pragma omp parallel num_threads(4) default(none) shared(sum,a)
    {
        #pragma omp sections nowait reduction(+:sum)
        {
            #pragma omp section
            { sum+=3; }
            #pragma omp section
            { sum+=8; }
        }
        #pragma omp barrier
        #pragma omp masked filter(1)
        { a[1]=sum; }
    }
    return a[1]!=37 || sum!=37;
}
EOF
cat > sclife.cpp <<'EOF'
#include <omp.h>
static int copies=0, dtors=0, assignments=0, privates=0;
struct Item {
    int n;
    Item(){n=12;__atomic_fetch_add(&privates,1,0);}
    Item(int x):n(x){}
    Item(const Item& x):n(x.n){__atomic_fetch_add(&copies,1,0);}
    Item& operator=(const Item& x){n=x.n;__atomic_fetch_add(&assignments,1,0);return *this;}
    ~Item(){__atomic_fetch_add(&dtors,1,0);}
};
int main(void) {
    Item initial(10), other(9);
    int vals[4]={0};
    #pragma omp parallel num_threads(4) default(none) shared(initial,other,vals)
    {
        int t=omp_get_thread_num();
        #pragma omp scope firstprivate(initial) private(other)
        {
            other.n+=t;
            initial.n+=other.n;
            vals[t]=initial.n;
        }
        Item local(1);
        #pragma omp single copyprivate(local) firstprivate(initial)
        { local.n=++initial.n; }
        vals[t]+=local.n;
    }
    if(copies!=8 || privates!=4 || dtors!=16 || assignments!=3 || initial.n!=10 || other.n!=9) return 6;
    for(int i=0;i<4;++i) if(vals[i]!=33+i)return 7;
    return 0;
}
EOF
for src in scwork scnow scsections sclife; do
    for opt in -O0 -O3; do
        "$host" -fopenmp -std=c++23 "$opt" "$src.cpp" -o reference
        "$c" --native-link -fopenmp -std=c++23 "$opt" "$src.cpp" -o run
        timeout 10 ./reference
        timeout 10 ./run
        if [ "$src" != sclife ]; then
            cp "$src.cpp" test.c
            "$cc" -fopenmp -std=c17 "$opt" test.c -o reference
            "$c" -fopenmp -std=c17 "$opt" -c test.c -o test.o
            "$cc" -fopenmp test.o -o mixed
            timeout 10 ./reference
            timeout 10 ./mixed
        fi
    done
done
for code in \
    '@ scope firstprivate(n) # { ++n; }' \
    '@ scope lastprivate(n) # { ++n; }' \
    '@ scope nowait nowait # { ++n; }' \
    '@ parallel default(none) # { @ scope firstprivate(n) # { ++n; } }' \
    '@ parallel private(n) # { @ scope reduction(+:n) # { ++n; } }' \
    '@ parallel private(n) # { @ sections reduction(+:n) # { ++n; } }' \
    '@ single # { @ scope # { ++n; } }' \
    '@ single # { @ taskgroup # { @ barrier # } }' \
    '@ masked filter(3.25) # { ++n; }' \
    '@ critical(test) # { @ taskgroup # { @ critical(test) # { ++n; } } }' \
    '@ sections # { }' \
    '@ parallel sections # { @ section # }' \
    '@ parallel sections nowait # { @ section # { ++n; } }' \
    '@ target parallel sections # { ++n; }' \
    '@ teams single # { ++n; }' \
    '@ simd # for(int i=0;i<4;++i){ @ parallel sections # { ++n; } }'; do
    {
        echo 'extern "C" void f(int n) {'
        printf '%s\n' "$code" | sed 's/#/\n/g;s/@/\n#pragma omp/g'
        echo '}'
    } >bad.cpp
    if "$host" -std=c++23 -fopenmp -c bad.cpp -o bad.o 2>gcc.err; then exit 1; fi
    if "$c" --native-object -std=c++23 -fopenmp bad.cpp -o bad.o 2>err; then exit 1; fi
    grep -Eq 'OpenMP|not captured' err
done
echo 'native OpenMP scope and sections tests passed'
