#!/bin/sh
# A detached task can be fulfilled by a thread created outside libgomp.
set -eu
ulimit -c 0
c=$(realpath "$1")
cc=${CC:-gcc}
cxx=${CXX:-g++}
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
cd "$d"
export FTLC_NOCACHE=1 OMP_WAIT_POLICY=PASSIVE OMP_THREAD_LIMIT=4 OMP_DYNAMIC=false
cat >event.c <<'EOF'
#include <omp.h>
#include <pthread.h>
#include <stddef.h>
struct completion {
    pthread_t owner;
    omp_event_handle_t event;
    int ready, value;
};
static void *complete(void *ptr) {
    struct completion *q=(struct completion*)ptr;
    if (pthread_equal(pthread_self(),q->owner)) __builtin_abort();
    while (!__atomic_load_n(&q->ready,__ATOMIC_ACQUIRE)) {}
    q->value=37;
    omp_fulfill_event(q->event);
    return q;
}
static int finished;
static void *signal_done(void *p) {
    __atomic_store_n(&finished,1,__ATOMIC_RELEASE);
    return p;
}
int main(void) {
    struct completion q={0};
    q.owner=pthread_self();
    int token, observed=0;
    pthread_t th;
    if (pthread_create(&th,NULL,complete,&q)) return 1;
    #pragma omp parallel num_threads(3)
    #pragma omp single
    {
        omp_event_handle_t event;
        #pragma omp task detach(event) depend(out:token) shared(q)
        {
            q.event=event;
            __atomic_store_n(&q.ready,1,__ATOMIC_RELEASE);
        }
        #pragma omp task depend(in:token) shared(q,observed)
        { observed=q.value; }
    }
    void *answer=NULL;
    if (pthread_join(th,&answer) || answer!=&q || observed!=37) return 2;
    if (pthread_create(&th,NULL,signal_done,NULL) || pthread_detach(th)) return 3;
    while (!__atomic_load_n(&finished,__ATOMIC_ACQUIRE)) {}
    return 0;
}
EOF
cp event.c event.cpp
cat >attrs.c <<'EOF'
#include <pthread.h>
static void* run(void* p) { return p; }
int submit(pthread_t* t, pthread_attr_t* attrs) {
    return pthread_create(t,attrs,run,0);
}
EOF
cp attrs.c attrs.cpp
for lang in c cpp; do
    if [ "$lang" = c ]; then host=$cc; mode=-std=gnu17; flags=; else
        host=$cxx; mode=-std=gnu++23; flags=-fnative-cxx
    fi
    for opt in -O0 -O3; do
        "$host" "$mode" "$opt" -fopenmp "event.$lang" -lpthread -o ref
        timeout 8 ./ref
        "$c" "$mode" "$opt" -fopenmp $flags -c "event.$lang" -o event.o
        nm -u event.o >imports
        for sym in pthread_create pthread_join pthread_detach omp_fulfill_event; do
            grep -q " U $sym$" imports
        done
        "$host" -fopenmp event.o -lpthread -o app
        timeout 8 ./app
    done
    if "$c" "$mode" -fopenmp $flags -c "attrs.$lang" -o bad.o 2>err; then exit 1; fi
    grep -q 'pthread_create requires null thread attributes' err
done
