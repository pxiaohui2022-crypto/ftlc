#!/bin/sh
# C closure lifetimes, runtime task packets and OpenMP loop domains.
set -eu
ulimit -c 0
c=$(realpath "$1")
host=${CC:-gcc}
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
cd "$d"
export OMP_NUM_THREADS=4 OMP_DYNAMIC=false OMP_THREAD_LIMIT=4 OMP_WAIT_POLICY=passive FTLC_NOCACHE=1
cat >tasks.c <<'EOF'
#include <omp.h>
int main(void) {
    int issuer=-1, receiver=-1, busy=0, ack=0;
    int state[64]={0}, b[2]={7,8}, snapshot=0, final=0, dep=-1;
    int left=0, right=0, lo=1000, hi=-1000, seq[35]={0}, last=-1, sum=0;
    omp_event_handle_t event;
    #pragma omp parallel num_threads(4)
    #pragma omp single
    {
        issuer=omp_get_thread_num();
        // The issuer cannot execute the task while waiting on its child.
        #pragma omp task shared(receiver,busy,ack)
        {
            receiver=omp_get_thread_num();
            __atomic_store_n(&busy,1,3);
            double deadline=omp_get_wtime()+2;
            while (__atomic_load_n(&busy,2)!=2 && omp_get_wtime()<deadline) {}
            if (__atomic_load_n(&busy,2)==2) ack=1;
        }
        double deadline=omp_get_wtime()+2;
        while (!__atomic_load_n(&busy,2) && omp_get_wtime()<deadline) {}
        __atomic_store_n(&busy,2,3);
        #pragma omp taskwait
        #pragma omp task firstprivate(b) shared(snapshot) default(none)
        { ++b[0]; snapshot=b[0]+b[1]; }
        #pragma omp taskgroup
        {
            for (int i=0;i<64;++i) {
                #pragma omp task depend(out:state[i:1])
                { state[i]=2*i; }
                #pragma omp task depend(inout:state[i])
                { state[i]+=1; }
            }
            #pragma omp taskwait depend(in:state[5])
            dep=state[5];
        }
        #pragma omp task if(0) final(1) shared(final)
        {
            if (omp_in_final()) ++final;
            #pragma omp task shared(final)
            { if (omp_in_final()) ++final; }
        }
        #pragma omp task detach(event) depend(out:left) shared(left)
        { left=7; omp_fulfill_event(event); }
        #pragma omp task depend(in:left) shared(left,right)
        { right=left+1; }
        #pragma omp taskgroup task_reduction(min:lo) task_reduction(max:hi)
        {
            for (int i=-40;i<40;++i) {
                #pragma omp task in_reduction(min:lo) in_reduction(max:hi)
                { if (i<lo) lo=i; if (i>hi) hi=i; }
            }
        }
        #pragma omp taskloop collapse(2) grainsize(3) shared(seq) lastprivate(last)
        for (int i=0;i<5;++i) for (int j=0;j<7;++j) { ++seq[i*7+j]; last=i+j; }
        #pragma omp taskloop num_tasks(6) reduction(+:sum)
        for (int i=1;i<=100;++i) sum+=i;
    }
    if (receiver<0 || receiver==issuer || ack!=1) return 1;
    if (b[0]!=7 || snapshot!=16 || final!=2 || dep!=11) return 2;
    for (int i=0;i<64;++i) if (state[i]!=2*i+1) return 3;
    if (left!=7 || right!=8 || lo!=-40 || hi!=39) return 4;
    for (int i=0;i<35;++i) if (seq[i]!=1) return 5;
    return last!=10 || sum!=5050;
}
EOF
cat >env.c <<'EOF'
#include <omp.h>
int main(void) {
    int a[4]={2,3,4,5}, total=0, v=0, b=0, out[4]={0};
    #pragma omp parallel num_threads(4) default(firstprivate) shared(v) reduction(+:total,b)
    {
        int id=omp_get_thread_num();
        a[id]+=10;
        #pragma omp barrier
        for (int j=0;j<4;++j) total+=a[j];
        int m[2]={1,2};
        #pragma omp single copyprivate(m)
        { m[0]=5; m[1]=6; v=1; }
        b+=m[0]+m[1];
    }
    if (total!=96 || v!=1 || b!=44) return 1;
    #pragma omp parallel for num_threads(4) firstprivate(a) lastprivate(out)
    for (int i=0;i<4;++i) {
        ++a[i];
        for (int j=0;j<4;++j) out[j]=i+j;
    }
    for (int i=0;i<4;++i) if (a[i]!=i+2 || out[i]!=3+i) return 2;
    int hits[15]={0}, sum=0;
    #pragma omp parallel for schedule(static,1) reduction(+:sum)
    for (int *p=hits;p<hits+15;++p) { *p=omp_get_thread_num(); sum+=p-hits; }
    for (int i=0;i<15;++i) if (hits[i]!=i%4) return 3;
    if (sum!=105) return 4;
    sum=0;
    #pragma omp parallel for collapse(2) reduction(+:sum)
    for (int i=0;i<11;++i) for (int j=i;j<11;++j) sum+=i+j;
    return sum!=660;
}
EOF
for o in -O0 -O3; do
    for src in tasks env; do
        "$host" "$o" -std=c17 -fopenmp "$src.c" -o ref
        timeout 12s ./ref
        "$c" "$o" -std=c17 -fopenmp -c "$src.c" -o "$src.o"
        "$host" -fopenmp "$src.o" -o mixed
        timeout 12s ./mixed
    done
    nm -u tasks.o >symbols
    for sym in GOMP_task GOMP_taskloop_ull GOMP_taskwait_depend GOMP_taskgroup_reduction_register \
               GOMP_task_reduction_remap omp_fulfill_event; do
        grep -q " U $sym$" symbols
    done
done
cat >bad.c <<'EOF'
#include <omp.h>
void bad(void) {
    int wrong;
    #pragma omp task detach(wrong)
    { (void)wrong; }
}
EOF
if "$c" -std=c17 -fopenmp -c bad.c -o bad.o 2>err; then exit 1; fi
grep -q 'expected OpenMP event handle' err
echo 'native C OpenMP task and capture tests passed'
