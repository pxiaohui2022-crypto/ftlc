#!/bin/sh
set -eu
export LC_ALL=C
c=$(realpath "$(command -v "$1")")
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
cd "$d"
build() { "$c" -std=c++26 -fmodules "$@"; }
reject() {
    printf '%s\n' "$@" > bad.cpp
    if build -c bad.cpp -o bad.o >err 2>&1; then echo "accepted $*"; exit 1; fi
    grep -q 'error:' err || { cat err; exit 1; }
}
cat > values.cpp <<'EOF'
#define END ;
#define values() unused
#define ATTR [[]]
#line 11 "remapped.cpp"
export module values ATTR END
export int answer(){return 42;}
EOF
build -c values.cpp -o values.o
cat > main.cpp <<'EOF'
#pragma example
#define TARGET values
#define END ;
import TARGET END
#define KEY import
using import=int;
KEY n=42;
int main(){return answer()!=n;}
EOF
build main.cpp values.o -o run
./run
echo 'import values;' > use.hpp
printf '#include "use.hpp"\nint main(){return answer()!=42;}\n' > main.cpp
build main.cpp values.o -o run
./run
reject '#define KEY import' 'KEY values;' 'int main(){return 0;}'
reject '#define KEY import' 'KEY std;' 'int main(){return 0;}'
reject '#define KEY module' 'export KEY hidden;'
reject '#define name other' 'export module bad.name;'
reject '#define name other' 'export module bad:part.name;'
reject '#define name() other' 'export module bad:name();'
reject 'export module bad;' '#include "use.hpp"'
echo 'export module hidden;' > declaration.hpp
reject '#include "declaration.hpp"'
reject '# 11 "included.hpp" 1' 'export module hidden;' '# 12 "source.cpp" 2'
echo 'native module control-line tests passed'
