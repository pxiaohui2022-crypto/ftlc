#!/bin/sh
set -eu
ulimit -c 0
c=$(realpath "$1")
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
cd "$d"
cat > check.cpp <<'EOF'
constexpr int check(int x) pre(x>0) post(r:r<4) {
    contract_assert(x!=2);
    return x;
}
static_assert(check(1)==1);
int main(int argc, char**) { return check(argc-1) != argc-1; }
EOF
for o in -O0 -O3; do
    for sem in ignore observe enforce quick_enforce; do
        "$c" --native-link -fnative-cxx -std=c++26 -fcontracts "-fcontract-evaluation-semantic=$sem" \
            "$o" -DNDEBUG check.cpp -o check
        ./check ok 2>err
        test ! -s err
        for kind in pre assert post; do
            case "$kind" in
                pre) set -- ;;
                assert) set -- a b ;;
                post) set -- a b c d ;;
            esac
            rc=0
            ./check "$@" 2>err || rc=$?
            case "$sem" in
                ignore) test "$rc" = 0 && test ! -s err || exit 1 ;;
                observe) test "$rc" = 0; grep -q "assertion_kind: $kind, semantic: observe" err ;;
                enforce) test "$rc" = 134; grep -q "assertion_kind: $kind, semantic: enforce" err ;;
                quick_enforce) test "$rc" = 134; if grep -q 'assertion_kind:' err; then exit 1; fi ;;
            esac
        done
    done
done
cat > lib.cpp <<'EOF'
extern "C" int positive(int x) pre(x>0) { return x; }
EOF
cat > host.cpp <<'EOF'
#include <exception>
#include <cstdlib>
extern "C" int positive(int);
int main() { std::set_terminate([] { std::_Exit(72); }); return positive(-1); }
EOF
"$c" --native-link -std=c++26 -shared -Wl,-z,defs,-z,text lib.cpp -o libcheck.so
g++ host.cpp -L. -lcheck '-Wl,-rpath,$ORIGIN' -o host
rc=0
./host 2>err || rc=$?
test "$rc" = 72
grep -q 'assertion_kind: pre, semantic: enforce' err
cat > custom.cpp <<'EOF'
#include <contracts>
int main() { contract_assert(false); }
void handle_contract_violation(const std::contracts::contract_violation&) {}
EOF
if "$c" --native-link -std=c++26 custom.cpp -o custom 2>err; then exit 1; fi
grep -q 'custom contract violation handlers are unsupported' err
cat > constant.cpp <<'EOF'
constexpr int positive(int x) pre(x>0) { return x; }
static_assert(positive(0)==0);
int main() {}
EOF
if "$c" --native-link -std=c++26 constant.cpp -o check 2>err; then exit 1; fi
grep -q 'static assertion' err
"$c" --native-link -std=c++26 -fcontract-evaluation-semantic=observe constant.cpp -o check
./check 2>err
test ! -s err
echo 'bool predicate(int x){ if (x==42) throw 9; return true; }' > throwing.cpp
echo 'int main(int n,char**) { contract_assert(predicate(n)); }' >>throwing.cpp
if "$c" --native-link -std=c++26 throwing.cpp -o check 2>err; then exit 1; fi
grep -q 'potentially throwing contract predicates' err
cat > members.cpp <<'EOF'
#include <span>
static int check(std::span<int> s) pre(s.size()>0) {
    contract_assert(s.size()==3 && !s.empty());
    return 0;
}
int main(int n, char**) {
    int a[3]={};
    return check(std::span<int>(a, n==1 ? 3 : n==2 ? 2 : 0));
}
EOF
for o in -O0 -O3; do
    "$c" --native-link -fnative-cxx -std=c++26 -fcontracts "$o" members.cpp -o check
    ./check 2>err
    test ! -s err
    for kind in pre assert; do
        case "$kind" in pre) set -- a b ;; assert) set -- a ;; esac
        rc=0
        ./check "$@" 2>err || rc=$?
        test "$rc" = 134
        grep -q "assertion_kind: $kind, semantic: enforce" err
    done
done
for predicate in 's.at(0)==0' 's.size()==3 && may_throw()'; do
    cat > unsafe.cpp <<EOF
#include <span>
bool may_throw() noexcept(false) { return true; }
int main() { int a[3]={}; std::span<int> s(a); contract_assert($predicate); }
EOF
    if "$c" --native-link -std=c++26 unsafe.cpp -o check 2>err; then exit 1; fi
    grep -q 'potentially throwing contract predicates' err
done
echo 'native contract tests passed'
