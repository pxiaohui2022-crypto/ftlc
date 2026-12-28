// MIT License, see LICENSE
// Copyright (c) 2026 Rysana, Inc.

#pragma once
#include "front/ast.h"
#include "front/lexer.h"
#include "ir/passes.h"

namespace Ftl {

Program parse(LexResult& lx, usize user_start, bool cxx);

struct ParseSetup {
    const Vec<u8>* main_lines = nullptr;
    const Vec<u8>* foreign_lines = nullptr;
    const Vec<Pair<u32, u32>>* line_reads = nullptr;
    const Vec<Pair<u32, u32>>* foreign_reads = nullptr;
    const Vec<Vec<u32>>* unit_reads = nullptr;
    const Vec<Vec<u32>>* exact_reads = nullptr;
    const Vec<u8>* unit_langs = nullptr;
    usize c_lib_begin = 0, c_lib_end = 0;
    bool main_optional = false;
    bool native_cxx = false;
    bool gnu_vector_abi = false;
    // The driver owns the module names until parse() returns. Empty denotes
    // the global module, including declarations before a module declaration.
    StringView (*native_module_at)(SrcLoc) = nullptr;
    StringView native_module_init;
    SrcLoc native_private_begin;
    const Vec<String>* native_module_inits = nullptr;
    bool (*native_module_imported)(SrcLoc) = nullptr;
    StringView (*native_header_at)(SrcLoc) = nullptr;
    bool (*native_header_source)(SrcLoc) = nullptr;
    bool (*native_module_defined)(SrcLoc) = nullptr;
    bool (*native_module_unexported)(SrcLoc) = nullptr;
    bool (*native_explicit_export)(SrcLoc) = nullptr;
    bool (*native_module_dependency)(SrcLoc, u32) = nullptr;
    bool (*native_module_visible)(SrcLoc, SrcLoc) = nullptr;
    bool (*native_module_adl)(u32, u32) = nullptr;
    // Null means ordinary prelude lookup. A std-only import permits
    // global C names from these explicitly visible headers.
    const Vec<String>* (*native_standard_only)(SrcLoc) = nullptr;
    bool (*native_private_standard)(SrcLoc) = nullptr;
    const Vec<String>* (*native_private_headers)(SrcLoc) = nullptr;
    bool (*native_meta_header)(SrcLoc) = nullptr;
};
extern ParseSetup parse_setup;
String itanium_module(StringView module, bool partition = false);

void report_unused_functions(const Program& prog, const UnorderedSet<const Func*>& reached);
void report_inline_notes(const Program& prog, Vec<IR::InlineNote> notes);

void set_target_vector_bytes(int bytes);
extern int target_vector_bytes;
extern u64 target_isa_bits;
inline constexpr u64 isa_lowered = u64{1} << 63;
extern u64 (*target_attr_isa)(StringView spec);

}
