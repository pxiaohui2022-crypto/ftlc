#!/bin/sh
set -eu
ulimit -c 0
c=$(realpath "$1")
cxx=${CXX:-g++}
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
cd "$d"
export OMP_DYNAMIC=false OMP_WAIT_POLICY=passive
cat >scan.cpp <<'EOF'
extern "C" int omp_get_thread_num() noexcept;
extern "C" int omp_get_max_threads() noexcept;
int check_inclusive(int len) {
    double sum=1.5, arr[37]{};
    int best=10, b[37]{}, first[37]{}, second[37]{};
    #pragma omp parallel for default(none) shared(len,arr,b,first,second) reduction(inscan,+:sum) reduction(inscan,max:best)
    for(int i=0;i<len;++i) {
        int tmp=i;
        first[i]=omp_get_thread_num();
        sum+=tmp*0.25;
        if(tmp>best) best=tmp;
        #pragma omp scan inclusive(best,sum)
        int tmp=best;
        second[i]=omp_get_thread_num();
        arr[i]=sum; b[i]=tmp;
    }
    if(sum!=1.5+len*(len-1)*0.125 || best!=(len<=11?10:len-1)) return 1;
    unsigned mask=0;
    for(int i=0;i<len;++i) {
        if(arr[i]!=1.5+i*(i+1)*0.125 || b[i]!=(i<10?10:i)) return 2;
        if(first[i]!=second[i]) return 3;
        mask|=1u<<first[i];
    }
    if(len==37 && mask!=(1u<<omp_get_max_threads())-1) return 4;
    return 0;
}
int check_exclusive() {
    int sum=1,out[33]{};
    #pragma omp parallel
    {
        #pragma omp for reduction(inscan,+:sum)
        for(int i=65;i>0;i-=2) {
            out[i/2]=sum;
            #pragma omp scan exclusive(sum)
            sum+=i;
        }
    }
    int check=1;
    for(int i=65;i>0;i-=2) { if(out[i/2]!=check) return 5; check+=i; }
    return sum!=check ? 6 : 0;
}
// Composition of affine maps is associative, but permuting chunks changes b.
struct Compose { unsigned a,b; };
void join(Compose& left,const Compose& right) {
    left.b=left.b*right.a+right.b;
    left.a*=right.a;
}
#pragma omp declare reduction(comp:Compose:join(omp_out,omp_in)) initializer(omp_priv=Compose{1,0})
int check_order() {
    Compose x{1,5}; unsigned b[40]{};
    #pragma omp parallel for reduction(inscan,comp:x)
    for(int i=0;i<40;++i) {
        x.a=3; x.b=i+1;
        #pragma omp scan inclusive(x)
        b[i]=x.b;
    }
    unsigned val=5;
    for(unsigned j=0;j<40;++j) { val=val*3+j+1; if(b[j]!=val) return 7; }
    return x.b!=val ? 8 : 0;
}
int check_collapse() {
    int sum=1,out[5][7]{};
    #pragma omp parallel for collapse(2) reduction(inscan,+:sum)
    for(int i=0;i<5;++i) {
        for(int j=0;j<7;++j) {
            sum+=i*7+j;
            #pragma omp scan inclusive(sum)
            out[i][j]=sum;
        }
    }
    int expected=1;
    for(int i=0;i<5;++i) for(int j=0;j<7;++j) {
        expected+=7*i+j;
        if(out[i][j]!=expected) return 9;
    }
    return sum!=expected ? 10 : 0;
}
int main() {
    for(int n=0;n<=37;++n) {
        int e=check_inclusive(n);
        if(e) return e;
    }
    int e=check_exclusive();
    if(e) return e;
    e=check_order();
    if(e) return e;
    return check_collapse();
}
EOF
cat >serial.cpp <<'EOF'
int main(){
    int total=5,prefix[140]{};
    #pragma omp simd reduction(inscan,+:total)
    for(int i=0;i<140;++i){
        total+=i+1;
        #pragma omp scan inclusive(total)
        prefix[i]=total;
    }
    for(int i=0;i<140;++i) if(prefix[i]!=5+(i+1)*(i+2)/2)return 1;
    return total!=5+140*141/2;
}
EOF
for opt in -O0 -O3; do
    for compiler in "$cxx" "$c"; do
        "$compiler" -std=c++23 -fopenmp "$opt" -Werror scan.cpp -o run
        for t in 1 2 4; do OMP_NUM_THREADS=$t timeout 15s ./run; done
        "$compiler" -std=c++23 -fopenmp-simd "$opt" -Werror serial.cpp -o run
        ./run
    done
done
reject() {
    case_name=$1
    edit=$2
    shift 2
    sed "$edit" serial.cpp >bad.cpp
    for compiler in "$@"; do
        if "$compiler" -std=c++23 -fopenmp -c bad.cpp -o bad.o >bad.log 2>&1; then
            echo "$compiler accepted $case_name" >&2
            exit 1
        fi
        grep -q 'error:' bad.log || { cat bad.log; exit 1; }
    done
}
reject absent '/#pragma omp scan/d' "$cxx" "$c"
reject repeat '/#pragma omp scan/p' "$cxx" "$c"
reject mismatch 's/inclusive(total)/inclusive(prefix)/' "$cxx" "$c"
reject schedule 's/omp simd/omp parallel for schedule(static)/' "$cxx" "$c"
reject cross_scope 's/total+=i+1;/int k=i+1;total+=k;/;s/=total;/=total+k;/' "$cxx" "$c"
# OpenMP 5.2 sections 5.6 and 5.5.8. GCC 16 accepts these invalid forms.
reject write_scan_copy 's/=total;/=++total;/' "$c"
reject mixed 's/int total=5/int n=0,total=5/;s/omp simd/omp simd reduction(+:n)/' "$c"
echo 'native OpenMP inclusive and exclusive scan passed'
