#!/bin/sh
set -eu
export LC_ALL=C
c=$(realpath "$1")
host=${CXX:-g++}
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
cd "$d"
cat > pointer.cpp <<'EOC'
export module addr;
export int data[] = {1,2,3};
export inline int* ptr = data+1;
export inline constexpr int* start = data;
export inline const char* label = "slot";
export inline int& alias = data[2];
export const void* get_ptr(){return &ptr;}
export const void* get_label(){return &label;}
export int inc(int v){return v+10;}
export inline int (*fn)(int) = inc;
export inline int* slots[] = {data, data+1, data+2};
export inline int** ind = &ptr;
export inline int counter = 9;
EOC
cat > read.cpp <<'EOC'
import addr;
int main(){
 if (fn(7)!=17 || slots[2]!=data+2 || ind!=&ptr || counter!=9) return 3;
 if (ptr!=data+1 || *ptr!=2 || start!=data || &ptr!=get_ptr()) return 1;
 if (&alias!=data+2 || alias!=3 || &label!=get_label() || label[2]!='o') return 2;
 alias=13;
 return data[2]!=13;
}
EOC
for opt in -O0 -O3; do
    for unit in pointer read; do
        "$host" -std=c++23 -fmodules-ts -fPIC "$opt" -c "$unit.cpp" -o "$unit.g.o"
        "$c" -std=c++23 -fmodules -fPIC "$opt" -c "$unit.cpp" -o "$unit.f.o"
    done
    readelf -gW pointer.f.o | grep -q '\.rela\.data\._ZW4addr3ptr'
    readelf -rW pointer.f.o | grep -q 'R_X86_64_64 .*_ZW4addr4data + 4'
    readelf -rW read.f.o | grep -q 'R_X86_64_64 .*_ZW4addr3inci + 0'
    for lib in f g; do
        "$host" -shared -Wl,--fatal-warnings,-z,text,-z,defs "pointer.$lib.o" -o libaddr.so
        for client in f g; do
            "$host" -Wl,--fatal-warnings,--gc-sections,-z,text "read.$client.o" "pointer.$lib.o" -o run
            ./run
            "$host" -Wl,--fatal-warnings,-z,text "read.$client.o" -L. -laddr '-Wl,-rpath,$ORIGIN' -o dynamic
            ./dynamic
        done
    done
done
echo 'native module COMDAT relocation tests passed'
