#!/bin/sh
set -eu
ulimit -c 0
c=$(realpath "$1")
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
cd "$d"
export OMP_DYNAMIC=false OMP_WAIT_POLICY=passive OMP_NUM_THREADS=4
cat > scopes.cpp <<'EOF'
extern "C" int omp_get_thread_num() noexcept;
int test_priv(){
int x=7,y=3,sum=0;
#pragma omp parallel firstprivate(x) private(y) reduction(+:sum) num_threads(2+2)
{y=x++;sum=y;}
return x!=7||y!=3||sum!=28;
}

int test_shared(){
int v[4]={};
#pragma omp parallel default(none) shared(v)
{v[omp_get_thread_num()]=1;}
return v[0]+v[1]+v[2]+v[3]!=4;
}

int test_red(){
int prod=1,t=255,x=0,v=1;
#pragma omp parallel for reduction(*:prod) reduction(&:t) reduction(^:x) reduction(&&:v)
for(int i=0;i<6;++i) {prod*=i+1;t&=~(1<<i);x^=i;v=v&&i<6;}
return prod!=720 || t!=192 || x!=1 || !v;
}

int test_orphan(){
static int sum=2;
#pragma omp for reduction(+:sum)
for(int i=0;i<10;++i) sum+=i;
#pragma omp barrier
return sum!=47;
}

int test_last(){
int k=9, x=4;
#pragma omp parallel for lastprivate(k) firstprivate(x) lastprivate(x)
for(k=0;k<12;++k) {x=k*2; if(k%2) continue;}
return k!=12 || x!=22;
}

int test_single(){
int a[4]={}, n=0;
#pragma omp parallel
{ int x=0;
#pragma omp single copyprivate(x)
 {++n;x=23;}
 a[omp_get_thread_num()]=x;
#pragma omp single nowait
 {++n;}
}
return n!=2 || a[0]+a[1]+a[2]+a[3]!=92;
}

int test_sync(){
int a=0,b=0,c=0;
#pragma omp parallel
{
#pragma omp critical(counter)
{++a;}
#pragma omp master
{b=omp_get_thread_num()+1;}
#pragma omp masked filter(2)
{c=omp_get_thread_num()+1;}
#pragma omp flush(a)
}
return a!=4 || b!=1 || c!=3;
}

int test_sections(){
int a=0,b=0,c=0,x=0;
#pragma omp parallel sections reduction(+:x)
{
#pragma omp section
 {++a;x+=5;}
#pragma omp section
 {++b;x+=2;}
#pragma omp section
 {++c;x+=3;}
}
return a!=1 || b!=1 || c!=1 || x!=10;
}

int test_loop(){
int k=0;
#pragma omp parallel for ordered schedule(guided,2)
for(int i=20;i>0;i-=2) {
#pragma omp ordered
 {if(i!=20-k*2) k=-1; else ++k;}
}
return k!=10;
}

int test_nested(){
int n=0;
#pragma omp parallel num_threads(2)
{
#pragma omp parallel if(0)
{
#pragma omp atomic
n++;
}
}
return n!=2;
}

int main(){
    if (test_priv()) return 1;
    if (test_shared()) return 2;
    if (test_red()) return 3;
    if (test_orphan()) return 4;
    if (test_last()) return 5;
    if (test_single()) return 6;
    if (test_sync()) return 7;
    if (test_sections()) return 8;
    if (test_loop()) return 9;
    if (test_nested()) return 10;
    return 0;
}
EOF
cat > lock.cpp <<'EOF'
extern "C" void step(int *shared) noexcept {
    #pragma omp critical(common_name)
    { ++*shared; }
}
EOF
cat > mixed.cpp <<'EOF'
extern "C" void step(int*) noexcept;
int main() {
    int shared = 0;
    #pragma omp parallel for schedule(static,1)
    for (int i=0; i<20000; ++i) {
        if (i&1) step(&shared);
        else {
            #pragma omp critical(common_name)
            { ++shared; }
        }
    }
    return shared!=20000;
}
EOF
cxx=${CXX:-g++}
"$cxx" -std=c++23 -fopenmp -O3 scopes.cpp -o ref
./ref
for opt in -O0 -O3; do
    "$c" -std=c++23 -fopenmp "$opt" scopes.cpp -o run
    objdump -d run | grep -q 'mfence'
    nm -D run | grep -q GOMP_single_copy_start
    nm -D run | grep -q GOMP_sections_start
    for round in 1 2 3; do ./run; done
    for unit in lock mixed; do
        "$cxx" -std=c++23 -fopenmp "$opt" -c "$unit.cpp" -o "$unit.g.o"
        "$c" -std=c++23 -fopenmp "$opt" -c "$unit.cpp" -o "$unit.f.o"
        nm "$unit.f.o" | grep -q ' C .gomp_critical_user_common_name$'
    done
    for objects in 'lock.g.o mixed.f.o' 'lock.f.o mixed.g.o' 'lock.f.o mixed.f.o'; do
        "$cxx" -fopenmp $objects -o run
        ./run
    done
done
echo 'native OpenMP data, scheduling and synchronization passed'
