#!/bin/sh
set -eu
c=$(realpath "$1")
root=$(cd "$(dirname "$0")/.." && pwd)
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
cd "$d"

cat >ok.cpp <<'EOF'
static_assert(U'\N{GRINNING FACE}'==0x1f600);
static_assert(U'\N{LATIN CAPITAL LETTER A}'=='A');
static_assert(U'\N{GREEK SMALL LETTER ALPHA}'==0x3b1);
static_assert(U'\N{CJK UNIFIED IDEOGRAPH-4E00}'==0x4e00);
static_assert(U'\N{HANGUL SYLLABLE GAG}'==0xac01);
static_assert(U'\N{LINE FEED}'==0xa);
static_assert(U'\N{BYTE ORDER MARK}'==0xfeff);
static_assert(U'\N{PRESENTATION FORM FOR VERTICAL RIGHT WHITE LENTICULAR BRACKET}'==0xfe18);
static_assert(U'\N{GRINNING FACE WITH SMIL\
ING EYES}'==0x1f601);
constexpr int \N{GREEK SMALL LETTER ALPHA}=12;
constexpr int x\N{GREEK SMALL LETTER BETA}=13;
static_assert(α + xβ==25);
static_assert(sizeof("\N{GRINNING FACE}")==5);
static_assert(sizeof(R"(\N{GRINNING FACE})")==18);
int main(){return α!=12;}
static_assert(sizeof(u8"\N{LATIN SMALL LETTER AE}")==3);
static_assert(sizeof(u"\N{GRINNING FACE}")==3*sizeof(char16_t));
static_assert(sizeof(U"\N{GRINNING FACE}")==2*sizeof(char32_t));
static_assert(U'\N{HANGUL SYLLABLE HIH}'==0xd7a3);
static_assert(U'\N{CJK UNIFIED IDEOGRAPH-20000}'==0x20000);
static_assert(U'\N{TANGUT IDEOGRAPH-17000}'==0x17000);
static_assert(U'\N{KHITAN SMALL SCRIPT CHARACTER-18B00}'==0x18b00);
static_assert(U'\N{NUSHU CHARACTER-1B170}'==0x1b170);
static_assert(sizeof("\\N{INVALID}")==12);
EOF

cat >bad.txt <<'EOF'
auto a=U'\N{}';
auto a=U'\N{GRINNING FACE';
auto a=U'\N{GRINNING FACE }';
auto a=U'\N{ GRINNING FACE}';
auto a=U'\N{grinning face}';
auto a=U'\N{HANGUL SYLLABLE Q}';
auto a=U'\N{CJK UNIFIED IDEOGRAPH-4e00}';
auto a=U'\N{CJK UNIFIED IDEOGRAPH-4DC0}';
auto a=U'\N{CJK UNIFIED IDEOGRAPH-40000}';
auto a=U'\N{THIS IS NOT A UNICODE NAME THIS IS NOT A UNICODE NAME THIS IS NOT A UNICODE NAME THIS IS NOT A UNICODE NAME}';
int \N{LATIN CAPITAL LETTER A}=0;
EOF

for compiler in "$c" ${REFLECTION_CXX:+"$REFLECTION_CXX"}; do
    for opt in -O0 -O3; do
        "$compiler" -std=c++23 -Werror "$opt" ok.cpp -o run
        ./run
    done
    while read -r source; do
        printf '%s\n' "$source" >bad.cpp
        if "$compiler" -std=c++23 -fsyntax-only bad.cpp >err 2>&1; then
            echo "accepted invalid name: $source" >&2
            exit 1
        fi
        grep -q 'error:' err || { cat err >&2; exit 1; }
        if grep -q 'internal compiler error' err; then cat err >&2; exit 1; fi
    done <bad.txt
done

# [lex.universal.char] includes all aliases in NameAliases.txt. GCC 16
# does not recognize abbreviations, figments or this singleton pattern.
cat >aliases.cpp <<'EOF'
static_assert(U'\N{LF}'==10);
static_assert(U'\N{PADDING CHARACTER}'==0x80);
static_assert(U'\N{KHITAN SMALL SCRIPT CHARACTER-18CFF}'==0x18cff);
EOF
"$c" -std=c++23 -Werror -fsyntax-only aliases.cpp

# GCC 16 accepts a spurious leading zero here. UCD names match exactly.
cat >bad.cpp <<'EOF'
auto a=U'\N{CJK UNIFIED IDEOGRAPH-04E00}';
EOF
if "$c" -std=c++23 -fsyntax-only bad.cpp >err 2>&1; then exit 1; fi
grep -q 'unknown Unicode character name' err

# Regeneration is optional and uses only local files from Unicode 17.
if [ -n "${UCD_DIR:-}" ]; then
    cd "$root"
    "$c" -std=c++23 -O2 src/tools/mkunicode.cpp -o "$d/mkunicode"
    "$d/mkunicode" "$UCD_DIR" >"$d/unicode_names.inc"
    cmp src/front/unicode_names.inc "$d/unicode_names.inc"
fi
echo 'named universal character escape tests passed'
