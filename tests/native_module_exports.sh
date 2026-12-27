#!/bin/sh
set -eu
export LC_ALL=C
c=$(realpath "$(command -v "$1")")
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
cd "$d"
build() { "$c" -std=c++26 -fmodules "$@"; }
reject() {
    printf 'export module invalid;\n%s\n' "$1" > invalid.cppm
    if build -c invalid.cppm -o invalid.o > err 2>&1; then echo "accepted $1"; exit 1; fi
    grep -q "error:.*$2" err || { cat err; exit 1; }
}

# Implicit export on redeclaration applies to the entity, not the whole
# namespace, overload set or other declarators in the same declaration.
cat > core.cppm <<'EOF'
export module core;
namespace N {
    export struct Record;
    struct Record { int n; } hidden{7};
    export enum class Flag;
    enum class Flag { answer=42 };
    export template<class T> struct Box;
    template<class T> struct Box { T value; };
    export constexpr int value(int);
    constexpr int value(int n) { return n; }
    int value() { return 0; }
    struct Private { int x; };
}
export using Public = N::Private;
export using enum N::Flag;
export namespace traits {
    template<class T> struct Size { static constexpr int n=1; };
    template<class T> struct Size<T*> { static constexpr int n=42; };
}
EOF
cat > bridge.cppm <<'EOF'
export module bridge;
import core;
export using N::Record;
export using N::Box;
export using N::Flag;
export using N::Flag::answer;
export using PublicAlias = Public;
export template<class T> constexpr int run(T n) { return N::value(n) + traits::Size<T*>::n; }
EOF
cat > user.cpp <<'EOF'
import bridge;
static_assert(run(0) == 42);
int main() {
    if (Record{42}.n != 42 || Box<int>{42}.value != 42) return 1;
    return int(answer) != 42 || int(Flag::answer) != 42 || PublicAlias{42}.x != 42;
}
EOF
build -c core.cppm -o core.o
build -c bridge.cppm -o bridge.o
build user.cpp bridge.o core.o -o run
./run
for expr in 'N::hidden.n' 'N::value()'; do
    printf 'import core;\nint main() { return %s; }\n' "$expr" > leak.cpp
    if build -c leak.cpp -o leak.o >err 2>&1; then echo "accepted $expr"; exit 1; fi
    grep -q 'error:' err
done
for decl in 'struct X; export struct X {};' 'int f(int); export int f(int n) { return n; }' \
    'enum class E; export enum class E { a };' 'extern int n; export int n=1;' \
    'template<class T>struct X; export template<class T>struct X{};'; do
    reject "$decl" 'follows a non-exported declaration'
done
for decl in 'namespace N { struct X {}; } export using N::X;' \
    'namespace N { static int n=1; } export using N::n;' \
    'namespace N { int f(int); export int f(double); } export using N::f;' \
    'enum class Flag { a }; export using enum Flag;' 'enum class Flag { a }; export using Flag::a;'; do
    reject "$decl" 'external linkage'
done
reject 'export template<class T>struct X{}; export template<class T>struct X<T*>{};' 'partial specialization'
reject 'export template<class T>int v=1; export template<class T>int v<T*> =2;' 'partial specialization'
reject 'namespace { namespace N { export int f(); } }' 'unnamed namespace'
reject 'export namespace { int n; }' 'unnamed namespace'
echo 'native module export tests passed'
