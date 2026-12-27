#!/bin/sh
set -eu
c=$(realpath "$(command -v "$1")")
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
cd "$d"

cat >special.cpp <<'EOF'
#include <meta>
using namespace std::meta;
struct Root {
    virtual ~Root() = 0;
    virtual int inspect(int) const;
};
struct Leaf : Root {
    int inspect(int) const;
};
struct AliasLeaf : Leaf {};
using Alias = Leaf;
struct Hidden : Root { int inspect(double); };
static_assert(is_pure_virtual(^^Root::~Root));
static_assert(is_override(^^Leaf::inspect) && !is_override(^^Hidden::inspect));
static_assert(is_virtual(^^Leaf::~Leaf) && is_override(^^Leaf::~Leaf));
static_assert(!is_user_declared(^^Leaf::~Leaf) && is_defaulted(^^Leaf::~Leaf));
static_assert((^^Leaf::~Leaf) == ^^Alias::~Alias);
static_assert(is_override(^^AliasLeaf::~AliasLeaf));
static_assert(!is_override(^^Root::~Root));
consteval int count_destructors() {
    int count = 0;
    for (info m : members_of(^^Leaf, access_context::unchecked()))
        if (is_destructor(m)) {
            if (m != ^^Leaf::~Leaf) throw 1;
            ++count;
        }
    return count;
}
static_assert(count_destructors() == 1);
template<class> struct Box {};
static_assert(is_destructor(^^Box<int>::~Box));
struct Removed { virtual ~Removed() = delete; };
struct Throwing { ~Throwing() noexcept(false); };
static_assert(is_deleted(^^Removed::~Removed) && is_virtual(^^Removed::~Removed));
static_assert(!is_noexcept(^^Throwing::~Throwing));
struct Record { Record(const Record&); };
static_assert(is_defaulted(^^Record::operator=) && is_copy_assignment(^^Record::operator=));
static_assert(!is_user_provided(^^Record::operator=));
EOF
cat >ambiguous.cpp <<'EOF'
#include <meta>
struct Record {};
constexpr auto r = ^^Record::operator=;
EOF
for compiler in "$c" ${REFLECTION_CXX:+"$REFLECTION_CXX"}; do
    "$compiler" -std=c++26 -freflection -c special.cpp -o special.o
    if "$compiler" -std=c++26 -freflection -c ambiguous.cpp -o bad.o >bad.log 2>&1; then
        echo "$compiler accepted the overloaded implicit assignment operators" >&2
        exit 1
    fi
    grep -q 'error:' bad.log || { cat bad.log >&2; exit 1; }
done
