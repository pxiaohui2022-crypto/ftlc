#!/bin/sh
set -eu
c=$(realpath "$1")
cc=${CC:-gcc}
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
cd "$d"
export FTLC_NOCACHE=1
cat >caller.c <<'END'
extern int translated(int) __asm__("api_entry");
extern int translated(int);
int call(int x) { return translated(x); }
END
cat >impl.c <<'END'
extern int translated(int) __asm__("api_entry");
int translated(int x) { return 3*x+2; }
END
cat >main.c <<'END'
extern int call(int);
int main(void) { return call(11)!=35; }
END
for opt in -O0 -O3; do
    "$c" -std=c17 --native-object "$opt" -c caller.c -o caller.o
    nm -u caller.o | grep -q ' U api_entry$'
    "$cc" caller.o impl.c main.c -o check
    ./check
    "$c" -std=c17 --native-object "$opt" -c impl.c -o impl.o
    nm -g impl.o | grep -q ' T api_entry$'
    "$cc" impl.o caller.c main.c -o check
    ./check
done
echo 'native C function labels passed'
