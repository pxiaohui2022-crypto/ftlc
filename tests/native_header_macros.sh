#!/bin/sh
set -eu
export LC_ALL=C
c=$(realpath "$(command -v "$1")")
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
cd "$d"
build() { "$c" -std=c++26 -fmodules "$@"; }
header() { build -fmodule-header -x c++-header "$1"; }
check() { build use.cpp -o run; ./run; }
cat > first.hpp <<'EOF'
#define LEVEL 1
#define ADD(x) ((x)+1)
#define REMOVE 8
#define CLOSE ]]
EOF
header first.hpp
cat > replace.hpp <<'EOF'
import "first.hpp";
#undef LEVEL
#undef ADD
#undef REMOVE
#define LEVEL 2
#define ADD(x) ((x)+2)
EOF
header replace.hpp
cat > final.hpp <<'EOF'
import "replace.hpp";
#undef LEVEL
#define LEVEL 3
EOF
header final.hpp
cat > other.hpp <<'EOF'
#define LEVEL 7
#define ADD(x) ((x)+7)
EOF
header other.hpp
echo 'import "first.hpp";
#undef LEVEL
#undef ADD' > cancel.hpp
header cancel.hpp
echo 'import "first.hpp";
import "other.hpp";' > both.hpp
header both.hpp
for order in 'first replace final' 'final first replace' 'replace final first'; do
    : >use.cpp
    for h in $order; do echo "import \"$h.hpp\";" >> use.cpp; done
    cat >> use.cpp <<'EOF'
#ifdef REMOVE
#error a later direct import resurrected a suppressed definition
#endif
int main() { return LEVEL!=3 || ADD(40)!=42; }
EOF
    check
done
# Only first.hpp's definitions are withdrawn. Neither the other header
# nor the importing TU loses its independent definition.
echo 'import "both.hpp";
import "cancel.hpp";
int main(){ return LEVEL!=7 || ADD(35)!=42; }' > use.cpp
check
echo '#define LEVEL 42
import "first.hpp";
import "cancel.hpp" [[ CLOSE;
int main(){ return LEVEL!=42; }' > use.cpp
check
echo 'import "first.hpp";
#undef LEVEL
import "cancel.hpp";
import "first.hpp";
#ifdef LEVEL
#error second import unexpectedly reset the point of definition
#endif
int main(){}' > use.cpp
check
echo 'import "both.hpp";
#undef LEVEL
#define LEVEL 42
int main() { return LEVEL!=42; }' > use.cpp
check
for use in 'int x=LEVEL;' 'int x=ADD(1);' '#define LEVEL 1'; do
    echo 'import "both.hpp";' > bad.cpp
    echo "$use" >> bad.cpp
    rc=0
    build -c bad.cpp -o bad.o >err 2>&1 || rc=$?
    test "$rc" -gt 0 && test "$rc" -lt 128 && grep -q 'error:.*macro' err || { cat err; exit 1; }
done
echo '#define throw(...) noexcept' > keyword.hpp
header keyword.hpp
echo 'import "keyword.hpp";
#ifdef throw
#error C++ keyword macro escaped a header unit
#endif
int main(){}' > use.cpp
check
echo 'native header unit macro tests passed'
