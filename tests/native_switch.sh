#!/bin/sh
set -eu
c=$(realpath "$1")
host=${CXX:-g++}
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
cd "$d"
cat > switch.cpp <<'EOF'
extern "C" long dense(int tag,long y,long z) {
 switch (tag) {
  case -6: return y+6;
  case -5: return y-z*7;
  case -4: return z*(y-2);
  case -3: return z*11;
  case -2: return y/8-z;
  case -1: return z+100;
  case 0: return y*2;
  case 1: return z+21;
  case 2: return z/2;
  case 3: return (z+7)*13;
  case 4: return y*y-z;
  case 5: return y*9;
  case 6: return z*5;
  case 7: return y-z;
  case 8: return y*(z+3);
  case 9: return y*11;
  case 10: return y*13;
  case 11: return y*17;
  case 12: return z*19;
  default:return y+z;
 }
}
extern "C" long loops(int seed,long a,long b,long c,long d,long e,long f,long g) {
    long r=seed;
    for (int j=0; j<50; ++j) {
        switch((seed+j)&15) {
            case 0: r+=a+2; break;
            case 1: r-=b; break;
            case 2: r^=3*c; break;
            case 3: r+=d+7; break;
            case 4: r+=e+3; break;
            case 5: r+=f*g; break;
            case 6: r-=a+g; break;
            case 7: r+=b+c; break;
            case 8: r^=e+f; break;
            case 9: r-=2*b; break;
            case 10: r+=g+14; break;
            case 11: r-=f+15; break;
            case 12: r+=a*b; break;
            case 13: r^=e*f; break;
            case 14: r+=d-f; break;
            default: r-=g-d;
        }
    }
    return r+a+b+c+d+e+f+g;
}
EOF
cat > caller.cpp <<'EOF'
#include <initializer_list>
extern "C" long dense(int,long,long), loops(int,long,long,long,long,long,long,long);
#define dense expected
#define loops expected_loops
#include "switch.cpp"
#undef dense
#undef loops
int main() {
    for (int i=-100; i<=100; ++i) {
        long a=i*7, b=i-1;
        if (dense(i,a,b)!=expected(i,a,b)) return 1;
        if (loops(i,a,b,3,4,5,6,7)!=expected_loops(i,a,b,3,4,5,6,7)) return 2;
    }
    for (int i : {-2147483647-1,2147483647}) if (dense(i,2,4)!=6) return 3;
}
EOF
for opt in -O0 -O3; do
    "$c" --native-object -c "$opt" switch.cpp -o switch.o
    "$host" -shared -Wl,-z,text,-z,defs switch.o -o libswitch.so
    "$host" -std=c++20 -O2 caller.cpp -L. -lswitch '-Wl,-rpath,$ORIGIN' -o run
    ./run
done
echo 'native PIC switch tests passed'
