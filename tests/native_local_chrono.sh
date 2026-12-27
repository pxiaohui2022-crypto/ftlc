#!/bin/sh
set -eu
c=$(realpath "$1")
host=${CXX:-g++}
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
cd "$d"
cat >clock.cpp <<'EOF'
#include <chrono>
extern "C" long sample(int k) {
    using namespace std::chrono;
    if (k==0) return system_clock::now().time_since_epoch().count();
    if (k==1) return steady_clock::now().time_since_epoch().count();
    return system_clock::to_time_t(system_clock::from_time_t(123456));
}
EOF
cat >main.cpp <<'EOF'
#include <time.h>
extern "C" long sample(int);
long stamp(int id) {
    timespec t{};
    clock_gettime(id,&t);
    return t.tv_sec*1000000000L+t.tv_nsec;
}
int main(){
    for(int k=0;k<2;++k){
        int id=k?CLOCK_MONOTONIC:CLOCK_REALTIME;
        long a=stamp(id),b=sample(k),c=stamp(id);
        if(a>b || b>c)return 1;
    }
    return sample(2)!=123456;
}
EOF
for opt in -O0 -O3;do
    "$c" -std=c++23 -fopenmp -fnative-cxx "$opt" -c clock.cpp -o clock.o
    nm -u clock.o | grep -q clock_gettime
    "$host" -std=c++23 "$opt" main.cpp clock.o -o a
    ./a
done
