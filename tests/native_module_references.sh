#!/bin/sh
set -eu
export LC_ALL=C
c=$(realpath "$(command -v "$1")")
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
cd "$d"
build() { "$c" -std=c++26 -fmodules "$@"; }
cat > refs.cppm <<'EOF'
export module refs;
export int value=42;
int& first=value;
export int& second=first;
export const int& view=value;
export int read(){return value;}
export int (&reader)()=read;
constexpr int add(int x){return x+1;}
export int (&increment)(int)=add;
static int local_fn(){return 5;}
export int (&private_fn)()=local_fn;
export int data[3]={1,2,3};
export int& element=data[1];
export struct Record { int a,b; };
export Record record{6,7};
export int& member=record.b;
export int calls=0;
int& choose(){++calls; return value;}
export int& dynamic=choose();
static int local=12;
export int& local_ref=local;
namespace { int hidden=13; }
export int& hidden_ref=hidden;
EOF
build -c refs.cppm -o refs.o
cat > main.cpp <<'EOF'
import refs;
constexpr int& alias=second;
constexpr auto& fn=reader;
constexpr auto& inc=increment;
constexpr auto& item=element;
constexpr auto& field=member;
static_assert(&alias==&value && &fn==&read && &item==&data[1] && &field==&record.b);
int main() {
    if (calls!=1 || &dynamic!=&alias || &fn!=&reader || &view!=&alias) return 1;
    if (local_ref!=12 || hidden_ref!=13 || item!=2 || field!=7) return 2;
    if (&inc!=&increment || inc(4)!=5 || private_fn()!=5) return 3;
    ++alias;
    return fn()!=43 || view!=43;
}
EOF
build -c main.cpp -o main.o >out 2>&1 || { cat out; exit 1; }
if grep -q 'Wstatic-assert-unchecked' out; then cat out; exit 1; fi
build main.o refs.o -o run
./run
for init in 'int& bad=view' 'auto& bad=dynamic' 'auto& bad=local_ref' 'auto& bad=hidden_ref' 'auto& bad=private_fn'; do
    printf 'import refs;\nconstexpr %s;\n' "$init" > bad.cpp
    if build -c bad.cpp -o bad.o >err 2>&1; then echo "accepted $init"; exit 1; fi
    grep -q 'error:' err || { cat err; exit 1; }
done
echo 'native module constant reference tests passed'
