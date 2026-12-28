#!/bin/sh
set -eu
c=$(realpath "$1")
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
cd "$d"
export OMP_DYNAMIC=false OMP_WAIT_POLICY=passive
cat > schedules.cpp <<'EOF'
extern "C" int omp_get_thread_num();
extern "C" int omp_get_num_threads();
int check(int n, int team, int chunk, bool fixed_runtime) {
    int fixed[260]{}, dynamic[260]{}, guided[260]{}, runtime[260]{}, automatic[260]{};
    int count[260]{}, used=0;
    #pragma omp parallel for num_threads(team) schedule(static,chunk+1) reduction(|:used)
    for (int i=0; i<n; ++i) {
        fixed[i] = omp_get_thread_num()+1;
        used |= 1 << omp_get_thread_num();
    }
    if (n >= team*(chunk+1) && used != (1<<team)-1) return 1;
    #pragma omp parallel num_threads(team)
    {
        #pragma omp for schedule(dynamic,chunk)
        for (int i=0; i<n; ++i) {
            dynamic[i] = omp_get_thread_num()+1;
            __atomic_fetch_add(&count[i],1,0);
        }
        #pragma omp for schedule(guided,chunk+1)
        for (int i=n-1; i>=0; --i) {
            if (i%3==0) continue;
            guided[i] = omp_get_num_threads();
        }
        #pragma omp for schedule(runtime)
        for (int i=0; i<n; ++i) runtime[i] = omp_get_thread_num()+1;
        #pragma omp for schedule(auto)
        for (int i=0; i<n; ++i) automatic[i] = omp_get_num_threads();
        #pragma omp for schedule(monotonic:dynamic,2)
        for (int i=0; i<n; ++i) __atomic_fetch_add(&count[i],2,0);
        #pragma omp for schedule(nonmonotonic:guided)
        for (int i=0; i<n; ++i) __atomic_fetch_add(&count[i],4,0);
        #pragma omp for schedule(nonmonotonic:static,3)
        for (int i=0; i<n; ++i)
            if (omp_get_thread_num() == i/3%team) __atomic_fetch_add(&count[i],8,0);
    }
    for (int i=0; i<n; i++) {
        if (fixed[i]!=1+i/(chunk+1)%team) return 2;
        if (count[i]!=15 || automatic[i]!=team || guided[i]!=(i%3?team:0)) return 3;
        if (dynamic[i]<1 || dynamic[i]>team || dynamic[i]!=dynamic[(i/chunk)*chunk]) return 4;
        if (runtime[i]<1 || runtime[i]>team || (fixed_runtime && runtime[i]!=1+i/3%team)) return 5;
    }
    return fixed[n] || dynamic[n] || guided[n] || runtime[n] || automatic[n] || count[n];
}
int main(int argc, char**) {
    for (int team=1; team<=4; ++team)
        for (int n=0; n<=257; n=n*2+1)
            if (int error=check(n,team,1+n%7,argc==1)) return error;
    return 0;
}
EOF
for variant in ref ft0 ft3; do
    case "$variant" in
        ref) set -- "${CXX:-g++}" -O3 ;;
        ft0) set -- "$c" --native-link -O0 ;;
        ft3) set -- "$c" --native-link -O3 ;;
    esac
    "$@" -std=c++23 -fopenmp schedules.cpp -o run
    OMP_SCHEDULE=static,3 ./run
    for policy in dynamic,2 guided,4 auto; do OMP_SCHEDULE=$policy ./run variable; done
    if [ "$variant" != ref ]; then
        nm -D run >symbols
        for kind in static dynamic guided runtime; do
            grep -q "GOMP_loop_ull_${kind}_start" symbols
            grep -q "GOMP_loop_ull_${kind}_next" symbols
        done
        grep -q GOMP_loop_end_nowait symbols
    fi
done
# A huge chunk still covers this range exactly once. Multiplying the
# unchecked size by a worker number can wrap and assign the range twice.
cat > wide.cpp <<'EOF'
int main() {
    unsigned long long c=1ULL<<63;
    int a[33]={};
    #pragma omp parallel for schedule(static,c) num_threads(4)
    for(int i=0; i<33; i++) __atomic_fetch_add(&a[i],1,0);
    #pragma omp parallel for schedule(dynamic,c) num_threads(4)
    for(int i=0; i<33; i++) __atomic_fetch_add(&a[i],1,0);
    for(int i=0; i<33; i++) if(a[i]!=2) return 1;
}
EOF
"$c" --native-link -fopenmp -O3 wide.cpp -o wide
./wide
for clause in 'schedule(auto,1)' 'schedule(runtime,3)' 'schedule(unknown)' \
    'schedule(static,2) schedule(dynamic)' 'schedule(dynamic,0)' 'schedule(guided,-1)' \
    'schedule(monotonic,nonmonotonic:guided)' 'ordered schedule(nonmonotonic:static)' \
    'ordered schedule(nonmonotonic:dynamic)' 'schedule(static,1.5)'; do
    printf 'int main(){\n#pragma omp parallel for %s\nfor(int i=0;i<4;i++){}\n}\n' "$clause" >bad.cpp
    if "$c" --native-link -std=c++23 -fopenmp -c bad.cpp -o bad.o 2>err; then
        echo "unexpected success for $clause" >&2; exit 1
    fi
    grep -q OpenMP err || { cat err >&2; exit 1; }
done
echo 'native OpenMP schedule tests passed'
