#!/bin/sh
set -eu
c=$(realpath "$(command -v "$1")")
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
cd "$d"

cat >try.cpp <<'EOF'
struct Base { int i; };
struct Derived : Base {};
struct Trace { int& n; constexpr ~Trace() { ++n; } };

constexpr int probe(int& cleanups, int n) {
    Trace local{cleanups};
    if (n == 1) throw n;
    if (n == 2) throw Derived{{n}};
    if (n == 3) throw double(n);
    return n;
}

constexpr int check(int n) {
    int cleanups = 0;
    try {
        try {
            Trace outer{cleanups};
            return probe(cleanups, n);
        } catch (int& i) {
            ++i;
            throw;
        }
    } catch (int i) {
        return cleanups * 10 + i;
    } catch (const Base& e) {
        return cleanups * 100 + e.i;
    } catch (...) {
        return -cleanups;
    }
}
static_assert(check(0) == 0);
static_assert(check(1) == 22);
static_assert(check(2) == 202);
static_assert(check(3) == -2);

constexpr int identity(int v) { return v; }
constexpr int negative(int v) { if (v < 0) throw v; return v; }
constexpr int argument(int v) {
    int cleanups = 0;
    try {
        Trace once{cleanups};
        return identity(negative(v));
    } catch (int) { return cleanups; }
}
static_assert(argument(-2) == 1);

int main(int argc, char**) {
    return check(argc) != 22 || check(argc+1) != 202 || check(argc+2) != -2;
}
EOF

cat >meta.cpp <<'EOF'
#include <meta>
#include <string_view>
#include <source_location>

namespace m = std::meta;
struct Item { int member; };
consteval bool name(m::info item) {
    try { return m::identifier_of(item) == "Item"; }
    catch (const m::exception& e) {
        return (e.from() == ^^m::identifier_of) && e.what()[0] != 0 && !e.u8what().empty();
    }
}

consteval unsigned measure(m::info t) {
    return m::size_of(t);
}
consteval unsigned size(m::info t) {
    try { return measure(t); }
    catch (const m::exception& e) { return (e.from() == ^^m::size_of) ? 42 : 0; }
}

consteval bool where() {
#line 200 "unit.cpp"
    try { (void)m::type_of(^^int); }
    catch (const m::exception& e) {
        const auto* p = &e;
        return (p->from() == ^^m::type_of) && m::identifier_of(e.from()) == "type_of"
            && e.where().line() == 200;
    }
    return false;
}
consteval bool recover() {
    try { (void)m::parent_of(^^int); }
    catch (const std::exception& e) { return e.what()[0] != 0; }
    return false;
}
consteval bool empty_info() {
    try { (void)m::type_of(m::info{}); }
    catch (...) { return true; }
    return false;
}
consteval bool custom() {
#line 250 "unit.cpp"
    try { throw m::exception(u8"错误", ^^Item); }
    catch (const m::exception& e) {
        return (e.from() == ^^Item) && e.u8what() == u8"错误" && e.where().line() == 250;
    }
}
consteval bool slice() {
    try { throw m::exception(std::string_view("more", 3), ^^int); }
    catch (const m::exception& e) {
        return e.u8what() == u8"mor" && e.what()[3] == 0;
    }
}

template<class T> struct Box {};
consteval bool substitution() {
    try { (void)m::substitute(^^Box, {}); }
    catch (const m::exception& e) {
        return (e.from() == ^^m::substitute) && m::is_function_template(e.from());
    }
    return false;
}
struct Mark { int& n; constexpr ~Mark() { ++n; } };
consteval bool unwind() {
    int n = 0;
    try {
        Mark local{n};
        (void)m::underlying_type(^^int);
    } catch (const m::exception& e) {
        return n == 1 && (e.from() == ^^m::underlying_type);
    }
    return false;
}
consteval bool copy() {
    m::exception original("custom", ^^int);
    try {
        m::exception error(original);
        throw error;
    } catch (const m::exception& e) {
        return e.u8what() == u8"custom" && (e.from() == ^^int);
    }
}

static_assert(name(^^Item) && name(^^int));
static_assert(size(^^int) == sizeof(int));
static_assert(size(^^void) == 42);
static_assert(where() && recover() && empty_info());
static_assert(custom() && slice());
static_assert(substitution() && unwind() && copy());
struct Stamp {
    int *trace;
    int id;
    constexpr ~Stamp() { *trace = 10 * *trace + id; }
};
consteval bool argument_cleanup() {
    int trace = 0;
    try {
        Stamp outer{&trace, 1};
        (void)m::identifier_of((Stamp{&trace, 2}, Stamp{&trace, 3}, ^^int));
    } catch (const m::exception&) { return trace == 321; }
    return false;
}
consteval bool parameter_scope(int value) {
    static_assert(m::variable_of(m::parameters_of(^^parameter_scope)[0]) == ^^value);
    try {
        // The invocation below is evaluated at namespace scope. The
        // temporary parameter list must also be destroyed on the throw.
        (void)m::variable_of(m::parameters_of(^^parameter_scope)[0]);
    } catch (const m::exception& e) { return (e.from() == ^^m::variable_of); }
    return false;
}
static_assert(argument_cleanup());
static_assert(parameter_scope(3));
static_assert(([:^^m::size_of:](^^short)) == sizeof(short));
static_assert((template [:^^m::extract:]<int>(m::reflect_constant(7))) == 7);
consteval void discarded() {
    try { (void)m::size_of(^^void); }
    catch (const m::exception&) { return; }
    throw 1;
}
int main() { discarded(); }
EOF

for compiler in "$c" ${REFLECTION_CXX:+"$REFLECTION_CXX"}; do
    for file in try.cpp meta.cpp; do
        "$compiler" -std=c++26 -freflection -O2 -Werror "$file" -o run
        ./run
    done
done

# A nontrivial exception object and its value parameter have independent
# lifetimes. Check both destructor effects along with the parameter copy.
cat >byvalue.cpp <<'EOF'
struct Error {
    int& count;
    constexpr Error(int& c) : count(c) {}
    constexpr Error(const Error& e) : count(e.count) { count += 10; }
    constexpr ~Error() { ++count; }
};
constexpr int checked(int n) {
    int count = 0;
    try { if (n) throw Error{count}; }
    catch (Error e) { ++e.count; }
    return count;
}
static_assert(checked(1) == 13);
int main(int argc, char**) { return checked(argc) != 13; }
EOF
for compiler in "$c" ${REFLECTION_CXX:+"$REFLECTION_CXX"}; do
    "$compiler" -std=c++26 -Werror -Wno-catch-value byvalue.cpp -o run
    ./run
done

# The constant evaluator also runs in object mode. Keep the native ABI's
# single scalar catch separate from the standalone nested-handler test.
cat >native.cpp <<'EOF'
constexpr int sign(int n) {
    try { if (n < 0) throw n; return n; }
    catch (int x) { return -x; }
}
static_assert(sign(-9) == 9);
int main(int argc, char**) { return sign(-argc) != argc; }
EOF
for src in native.cpp meta.cpp; do
    "$c" -std=c++26 -freflection --native-object -Werror -c "$src" -o check.o
    "${CXX:-g++}" check.o -o run
    ./run
done

reject() {
    printf '%s\n' '#include <meta>' "$1" 'static_assert(test(0));' >bad.cpp
    for compiler in "$c" ${REFLECTION_CXX:+"$REFLECTION_CXX"}; do
        if "$compiler" -std=c++26 -freflection -fsyntax-only bad.cpp >err 2>&1; then
            echo "unexpected acceptance by $compiler: $1" >&2
            exit 1
        fi
        grep -q 'error:' err || { cat err >&2; exit 1; }
    done
}
reject 'constexpr int test(int i) { if(!i) throw 1; return i; }'
reject 'constexpr int test(int i) { try { if(!i) throw; return i; } catch(...) { return 1; } }'
reject 'constexpr int test(int i) { try { return 1/i; } catch(...) { return 1; } }'
reject 'consteval bool test(int) { try { return std::meta::size_of(^^void); } catch(int) { return true; } }'
reject 'consteval bool test(int) { try { (void)std::meta::type_of(^^int); } catch(...) { throw; } return true; }'
reject 'consteval bool test(int) { try { return std::meta::identifier_of(3).empty(); } catch(...) { return true; } }'
reject 'consteval bool test(int) { const char* p = nullptr; try { (void)std::meta::type_of(^^int); }
    catch(const std::meta::exception& e) { p = e.what(); } return p[0] != 0; }'
reject 'consteval int checked() noexcept { return std::meta::size_of(^^void); }
    consteval bool test(int) { try { return checked(); } catch(...) { return true; } }'
reject 'constexpr bool test(int) { int* p = nullptr; try { throw 1; }
    catch(int e) { p = &e; } return *p == 1; }'
reject 'consteval void invalid() { (void)std::meta::size_of(^^void); }
    void demo() { invalid(); } constexpr bool test(int) { return true; }'
reject 'consteval bool test(int) { try { (void)std::meta::type_of(^^int); }
    catch(std::meta::exception& e) { e.from() = ^^int; } return true; }'
echo 'constant evaluation and reflection exception tests passed'
