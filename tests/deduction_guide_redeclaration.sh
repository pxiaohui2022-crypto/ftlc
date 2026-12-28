#!/bin/sh
set -eu
ulimit -c 0
c=$(realpath "$(command -v "$1")")
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
cd "$d"
cat >base.hpp <<'EOF'
template<class T> struct Box {
    template<class... Args> constexpr Box(Args...) {}
};
EOF
cat >overload.cpp <<'EOF'
#include "base.hpp"
#include <type_traits>
Box(int) -> Box<long>;
Box(double) -> Box<float>;
Box(char*) -> Box<unsigned>;
Box(const char*) -> Box<bool>;
Box(int, int) -> Box<char>;
Box(int, int, ...) -> Box<short>;
template<class T> Box(T) -> Box<T>;
static_assert(std::is_same_v<decltype(Box(1)), Box<long>>);
static_assert(std::is_same_v<decltype(Box(1.5)), Box<float>>);
template<class T> struct Ref {};
Ref(int&) -> Ref<int>;
Ref(const int&) -> Ref<float>;
Ref(int&&) -> Ref<char>;
template<class T> Ref(T&) -> Ref<T>;
template<class U> Ref(const U&) -> Ref<U>;
template<class T> requires(sizeof(T)>1) Ref(T) -> Ref<T>;
template<class T> requires(sizeof(T)==1) Ref(T) -> Ref<T>;
template<class T> Ref(T, T) -> Ref<T> requires(sizeof(T)>1);
template<class T> Ref(T, T) -> Ref<T> requires(sizeof(T)==1);
EOF
cat >invalid.txt <<'EOF'
Box(int) -> Box<int>; Box(int) -> Box<int>;
using Count = int; Box(Count) -> Box<int>; explicit Box(const int n) -> Box<long>;
Box(int*) -> Box<int>; Box(int v[]) -> Box<char>;
Box(int) -> Box<int>; Box(int n = 3) -> Box<long>;
template<class T> Box(T x) -> Box<T>; template<class U> Box(const U y) -> Box<U>;
template<class... Ts> Box(Ts...) -> Box<char>; template<class... Us> Box(Us...) -> Box<char>;
template<class T> Box(T) -> Box<T> requires(sizeof(T)>1); template<class U> Box(U) -> Box<U> requires(sizeof(U)>1);
EOF
cat >global.hpp <<'EOF'
#include "base.hpp"
Box(int) -> Box<char>;
EOF
cat >origin.cpp <<'EOF'
module;
#include "global.hpp"
export module origin;
export using ::Box;
export template<class T> struct Row {
    constexpr Row(short) {}
};
Row(short) -> Row<int>;
EOF
cat >api.cpp <<'EOF'
export module api;
import origin;
export using ::Box;
export using ::Row;
EOF
cat >use.cpp <<'EOF'
import api;
Box(double) -> Box<double>;
Row(int) -> Row<long>;
static_assert(__is_same(decltype(Box(1)), Box<char>));
static_assert(__is_same(decltype(Row(short(1))), Row<int>));
EOF
cat >conflict.cpp <<'EOF'
import api;
Box(int) -> Box<unsigned>;
Row(const short) -> Row<float>;
EOF
for compiler in "$c" ${REFLECTION_CXX:+"$REFLECTION_CXX"}; do
    "$compiler" -std=c++23 -Werror -fsyntax-only overload.cpp
    while IFS= read -r code; do
        printf '%s\n' '#include "base.hpp"' "$code" >bad.cpp
        if "$compiler" -std=c++23 -fsyntax-only bad.cpp >err 2>&1; then
            echo "accepted duplicate deduction guide in $code" >&2
            exit 1
        fi
        grep -q 'bad.cpp:2:.*error:' err && ! grep -q 'internal compiler error' err || { cat err >&2; exit 1; }
    done <invalid.txt
    for unit in origin api use; do
        "$compiler" -std=c++26 -fmodules -c "$unit.cpp" -o "$unit.o"
    done
    if "$compiler" -std=c++26 -fmodules -c conflict.cpp -o conflict.o >err 2>&1; then
        echo 'accepted conflicting deduction guides after import' >&2
        exit 1
    fi
    for line in 2 3; do
        grep -q "conflict.cpp:$line:.*error:" err || { cat err >&2; exit 1; }
    done
    if [ "$compiler" = "$c" ]; then
        [ "$(grep -c 'error: conflicting deduction guide' err)" = 2 ] || { cat err >&2; exit 1; }
    fi
done
echo 'deduction guide redeclarations and imports tests passed'
