#!/bin/sh
set -eu
c=$(realpath "$1")
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
cd "$d"
cat > api.cpp <<'EOF'
namespace outer::inner {
double scale(double x, double y) {
    auto product = [x](double a) { return x*a; };
    return product(y);
}
double scale(int x, double y) { return x*y+1; }
double dot(const double* a, const double* b, int n, double& sum, double& last) {
    sum = 0;
    for (int i=0; i<n; ++i) sum += a[i]*b[i];
    last = a[n-1];
    return sum;
}
}
int& alias(int& i) { return i; }
signed char sc(int x) { return (signed char)x; }
unsigned char uc(int x) { return (unsigned char)x; }
short ss(int x) { return (short)x; }
unsigned short us(int x) { return (unsigned short)x; }
bool negative(int x) { return x<0; }
EOF
cat > caller.cpp <<'EOF'
namespace outer::inner {
double scale(double, double);
double scale(int, double);
double dot(const double*, const double*, int, double&, double&);
}
int& alias(int&);
signed char sc(int);
unsigned char uc(int);
short ss(int);
unsigned short us(int);
bool negative(int);
int main() {
    using namespace outer::inner;
    double a[]={1.,2.,-3.}, b[]={2.,-1.,4.}, sum=0., last=3.;
    if (dot(a,b,3,sum,last)!=-12. || sum!=-12. || last!=-3.) return 1;
    if (scale(1.5,4.)!=6. || scale(3,4.)!=13.) return 2;
    int i=5;
    alias(i)=7;
    if (i!=7) return 3;
    for (int x=-131072; x<131072; ++x) {
        if (sc(x)!=(signed char)x || uc(x)!=(unsigned char)x) return 4;
        if (ss(x)!=(short)x || us(x)!=(unsigned short)x) return 5;
        if (negative(x)!=(x<0)) return 6;
    }
}
EOF
for o in -O0 -O3; do
    for f in api caller; do
        g++ -std=c++23 -fPIC "$o" -c "$f.cpp" -o "$f.g.o"
        "$c" --native-link -fnative-cxx -std=c++23 "$o" -c "$f.cpp" -o "$f.f.o"
    done
    for t in g f; do
        nm -g --defined-only -P "api.$t.o" | awk '$2=="T"{print $1}' | sort >"$t.nm"
        "$c" --native-link -shared -Wl,-z,defs,-z,text "api.$t.o" -o "lib$t.so"
    done
    cmp g.nm f.nm
    for t in g f; do
        for u in g f; do
            g++ "caller.$t.o" -L. "-l$u" '-Wl,-rpath,$ORIGIN' -o run
            ./run
        done
    done
done
echo 'struct P{int n:4;}; int bad(P p){return p.n;} int ok(){return 1;}' > bad.cpp
if "$c" --native-link -fnative-cxx -c bad.cpp -o bad.o 2>err; then exit 1; fi
grep -q 'unsupported exported C++ definition' err
cat > team.cpp <<'EOF'
namespace work {
int count(int n) {
    int sum = 0;
    #pragma omp parallel for reduction(+:sum) num_threads(2)
    for (int i=0; i<n; ++i) { sum += i; }
    return sum;
}
}
EOF
echo 'namespace work { int count(int); } int main() { return work::count(101)!=5050; }' > main.cpp
"$c" --native-link -fnative-cxx -fopenmp -O3 team.cpp main.cpp -o team
./team
echo 'native C++ tests passed'
