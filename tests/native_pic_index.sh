#!/bin/sh
set -eu
ulimit -c 0
c=$(realpath "$1")
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
cd "$d"
export OMP_DYNAMIC=false OMP_WAIT_POLICY=passive OMP_NUM_THREADS=4
cat > table.cpp <<'EOF'
extern "C" int table(int i) {
    const short values[] = {327, 19, 23, 15, 6, -1};
    return values[i] + "abyzef"[i] + ("0ZYXWVU"+1)[i];
}
extern "C" int entry(int i) {
    static const unsigned short arr[] = {17, 33, 56, 9, 2048, 18};
    return arr[i];
}

EOF
cat > main.cpp <<'EOF'
extern "C" int table(int), entry(int);
int main() {
    short v[]={327,19,23,15,6,-1};
    unsigned short a[]={17,33,56,9,2048,18};
    for (int i=0;i<6;++i)
        if (table(i)!=v[i]+"abyzef"[i]+"ZYXWVU"[i] || entry(i)!=a[i]) return 1;
    return 0;
}
EOF
for opt in -O0 -O3; do
    "$c" --native-object -fPIC "$opt" -c table.cpp -o table.o
    if readelf -rW table.o | grep -Eq 'R_X86_64_32(S)? '; then exit 1; fi
    "${CXX:-g++}" -shared -Wl,-z,text,-z,defs table.o -o libtable.so
    "${CXX:-g++}" main.cpp ./libtable.so -o run
    ./run
done
echo 'native PIC indexed literals passed'
