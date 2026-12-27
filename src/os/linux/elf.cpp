// MIT License, see LICENSE
// Copyright (c) 2026 Rysana, Inc.

#include "backend/backend.h"

namespace Ftl::Backend {

using namespace IR;

namespace {

constexpr u64 image_base = 0x400000;
constexpr u32 elf_headers_size = 64 + 4 * 56;
constexpr usize text_offset = target_os_windows ? os_info.max_page : (elf_headers_size + 15) & ~usize(15);
constexpr u64 page = os_info.max_page;

struct SymbolData {
    usize text_off, data_off, data_size, bss_end;
    u64 data_addr;
    usize ro_off, ro_size;
    u64 ro_addr;
    const Vec<u64>* glob_addr;
    const Vec<u8>* glob_live;
};
[[maybe_unused]] void append_symbols(
    Vec<u8>& head, Vec<u8>& tail, usize base, LinkImage& img, const IR::Module& m, const SymbolData& sd
) {
    auto pad = [&](usize a) {
        while ((base + tail.size()) % a) tail.push_back(0);
    };
    auto put = [&](const void* v, usize n) {
        tail.insert(tail.end(), static_cast<const u8*>(v), static_cast<const u8*>(v) + n);
    };
    auto put_v = [&](auto... v) { (put(&v, sizeof v), ...); };
    usize text_off = sd.text_off;
    Vec<Pair<usize, Function*>> fs;
    for (Function* f : m.funcs)
        if (f->text_pos >= 0) fs.push_back({usize(f->text_pos), f});
    stable_sort(fs, [](auto& a, auto& b) { return a.first < b.first; });
    enum : u16 { ShText = 1, ShData = 2, ShBss = 3, ShSymtab = 4, ShStrtab = 5, ShRodata = 6 };
    String strtab(1, '\0');
    pad(8);
    usize sym_off = base + tail.size();
    u8 zero[24] = {};
    put(zero, 24);
    struct Sym {
        StringView name;
        u8 type;
        u16 shndx;
        u64 addr, size;
    };
    Vec<Sym> syms;
    for (usize k = 0; k < fs.size(); ++k) {
        u64 addr = image_base + text_off + fs[k].first;
        u64 size = (k + 1 < fs.size() ? fs[k + 1].first : img.code_size) - fs[k].first;
        syms.push_back({fs[k].second->name, 2, ShText, addr, size});
    }
    if (img.debug || img.symbols)
        for (usize i = 0; i < m.globals.size(); ++i) {
            const Global& g = m.globals[i];
            if (!(*sd.glob_live)[i] || g.tls || g.name.empty() || g.name[0] == '.') continue;
            u64 addr = (*sd.glob_addr)[i];
            u16 sec = addr - sd.ro_addr < sd.ro_size ? ShRodata : g.zero ? ShBss : ShData;
            syms.push_back({g.name, 1, sec, addr, g.size});
        }
    UnorderedMap<StringView, u32> uses;
    for (const Sym& s : syms) ++uses[s.name];
    auto local = [&](const Sym& s) {
        StringView n = s.name;
        usize dot = n.rfind('.');
        bool numbered = dot != StringView::npos && dot + 1 < n.size()
            && std::all_of(n.begin() + dot + 1, n.end(), [](char c) { return c >= '0' && c <= '9'; });
        return uses[n] > 1 || numbered || n.find("(anonymous") != StringView::npos;
    };
    u32 n_local = 1;
    for (int pass = 0; pass < 2; ++pass)
        for (const Sym& s : syms) {
            if (local(s) != (pass == 0)) continue;
            n_local += pass == 0;
            u32 at = u32(strtab.size());
            append_shown_name(strtab, s.name);
            strtab += '\0';
            put_v(at, u8((pass == 0 ? 0x00 : 0x10) | s.type), u8{0}, s.shndx, s.addr, s.size);
        }
    usize sym_size = base + tail.size() - sym_off;
    usize str_off = base + tail.size();
    put(strtab.data(), strtab.size());
    Vec<Pair<const char*, String>> dwarf;
    if (img.debug) dwarf = dwarf_sections(img, image_base + text_off, m, *sd.glob_addr);
    Vec<usize> dwarf_off;
    for (auto& [name, bytes] : dwarf) {
        dwarf_off.push_back(base + tail.size());
        put(bytes.data(), bytes.size());
    }
    String shstr(1, '\0');
    auto shname = [&](const char* n) {
        u32 at = u32(shstr.size());
        shstr += n;
        shstr += '\0';
        return at;
    };
    usize shstr_off = base + tail.size();
    u32 n_text = shname(".text"), n_data = shname(".data"), n_bss = shname(".bss"), n_sym = shname(".symtab"),
        n_str = shname(".strtab"), n_ro = shname(".rodata");
    Vec<u32> n_dwarf;
    for (auto& d : dwarf) n_dwarf.push_back(shname(d.first));
    u32 n_shstr = shname(".shstrtab");
    put(shstr.data(), shstr.size());
    pad(8);
    usize sh_off = base + tail.size();
    auto sh = [&](u32 name, u32 type, u64 flags, u64 addr, u64 off, u64 size, u32 link, u32 info, u64 align,
                  u64 entsize) {
        put_v(name, type, flags, addr, off, size, link, info, align, entsize);
    };
    sh(0, 0, 0, 0, 0, 0, 0, 0, 0, 0);
    sh(n_text, 1, 6, image_base + text_off, text_off, img.code_size, 0, 0, img.code_align, 0);
    sh(n_data, 1, 3, sd.data_addr, sd.data_off, sd.data_size, 0, 0, 8, 0);
    sh(n_bss, 8, 3, sd.data_addr + sd.data_size, sd.data_off + sd.data_size, sd.bss_end - sd.data_size, 0, 0, 8,
       0);
    sh(n_sym, 2, 0, 0, sym_off, sym_size, ShStrtab, n_local, 8, 24);
    sh(n_str, 3, 0, 0, str_off, strtab.size(), 0, 0, 1, 0);
    sh(n_ro, 1, 2, sd.ro_addr, sd.ro_off, sd.ro_size, 0, 0, 8, 0);
    for (usize k = 0; k < dwarf.size(); ++k) sh(n_dwarf[k], 1, 0, 0, dwarf_off[k], dwarf[k].second.size(), 0, 0, 1, 0);
    sh(n_shstr, 3, 0, 0, shstr_off, shstr.size(), 0, 0, 1, 0);
    u16 shnum = u16(8 + dwarf.size());
    auto patch = [&](usize at, auto v) { std::memcpy(&head[at], &v, sizeof v); };
    patch(40, u64{sh_off}), patch(58, u16{64});
    patch(60, shnum), patch(62, u16(shnum - 1));
}

}

#if defined(FTL_OS_WINDOWS)
#include "os/windows/pe.h"
#endif

void write_executable(const char* path, LinkImage& img, IR::Module& m) {
    usize text_off = img.code_align > 16 && !target_os_windows
        ? (elf_headers_size + img.code_align - 1) & ~usize(img.code_align - 1)
        : text_offset;
    usize text_end = text_off + img.code_size;
    auto next_segment = [](u64 prev_end, usize off) {
        return ((prev_end + page - 1) & ~u64(page - 1)) + (target_os_windows ? 0 : off & (page - 1));
    };
    usize ro_off = (text_end + 15) & ~usize(15);
    u64 ro_addr = next_segment(image_base + text_end, ro_off);
    usize data_off = 0;
    u64 data_addr = 0;
    Vec<u8> glob_live(m.globals.size(), 0), str_live(m.strings.size(), 0);
    Vec<i32> work;
    for (auto& r : img.relocs) {
        if (r.kind != RelocKind::Abs32 && r.kind != RelocKind::Rel32 && r.kind != RelocKind::TpOff32
            && r.kind != RelocKind::A64MovAbs32
            && r.kind != RelocKind::A64MovTpOff32 && r.kind != RelocKind::A64AdrPage21)
            continue;
        if (r.is_string) str_live[r.index] = 1;
        else if (!glob_live[r.index]) {
            glob_live[r.index] = 1;
            work.push_back(r.index);
        }
    }
    while (!work.empty()) {
        i32 g = take_back(work);
        for (auto& r : m.globals[g].relocs) {
            if (r.global_index >= 0) {
                if (!glob_live[r.global_index]) {
                    glob_live[r.global_index] = 1;
                    work.push_back(r.global_index);
                }
            } else if (r.string_index >= 0) {
                str_live[r.string_index] = 1;
            }
        }
    }
    Vec<u8> ro_glob(m.globals.size(), 0);
    for (usize i = 0; i < m.globals.size(); ++i)
        ro_glob[i] = m.globals[i].readonly && !m.globals[i].zero && !m.globals[i].tls;
    for (i32 g : m.const_pool) ro_glob[g] = 1;
    Vec<u8> ro, data;
    {
        usize ro_bytes = 0, bytes = 64 + 64 + 64;
        for (usize i = 0; i < m.strings.size(); ++i)
            if (str_live[i]) ro_bytes += m.strings[i].size() + 1;
        for (usize i = 0; i < m.globals.size(); ++i)
            if (glob_live[i] && !(m.globals[i].zero && !m.globals[i].tls))
                (ro_glob[i] ? ro_bytes : bytes) +=
                    (m.globals[i].tls ? 2 * usize{m.globals[i].size} : m.globals[i].data.size()) + m.globals[i].align;
        ro.reserve(ro_bytes);
        data.reserve(bytes);
        prefault(data.data(), bytes);
    }
    Vec<u64> str_addr(m.strings.size(), 0), glob_addr(m.globals.size(), 0);
    UnorderedMap<StringView, u64> pooled;
    for (usize i = 0; i < m.strings.size(); ++i) {
        if (!str_live[i]) continue;
        auto [it, fresh] = pooled.emplace(StringView(m.strings[i]), ro_addr + ro.size());
        str_addr[i] = it->second;
        if (!fresh) continue;
        ro.insert(ro.end(), m.strings[i].begin(), m.strings[i].end());
        ro.push_back(0);
    }
    for (bool read_only : {true, false}) {
        if (!read_only) {
            data_off = (ro_off + ro.size() + 15) & ~usize(15);
            data_addr = next_segment(ro_addr + ro.size(), data_off);
        }
        Vec<u8>& buf = read_only ? ro : data;
        u64 base = read_only ? ro_addr : data_addr;
        for (usize i = 0; i < m.globals.size(); ++i) {
            auto& g = m.globals[i];
            if (g.zero || g.tls || !glob_live[i] || i32(i) == img.tcb || ro_glob[i] != read_only) continue;
            while ((base + buf.size()) % g.align) buf.push_back(0);
            glob_addr[i] = base + buf.size();
            buf.insert(buf.end(), g.data.begin(), g.data.end());
        }
    }
    auto align_data = [&](u32 al) {
        while ((data_addr + data.size()) % al) data.push_back(0);
    };
    auto image_at = [&](u64 addr) { return addr >= data_addr ? data.data() + (addr - data_addr) : ro.data() + (addr - ro_addr); };
    u32 tls_align = 64;
    for (usize i = 0; i < m.globals.size(); ++i)
        if (m.globals[i].tls && glob_live[i]) {
            if (m.globals[i].align > 4096)
                fatal("thread-local '%s' is aligned to %u bytes: ftlc supports at most 4096", m.globals[i].name.c_str(),
                      m.globals[i].align);
            tls_align = max(tls_align, m.globals[i].align);
        }
    align_data(tls_align);
    u64 tls_start = data_addr + data.size(), tls_init_start = 0;
    for (bool zero : {true, false})
        for (usize i = 0; i < m.globals.size(); ++i) {
            auto& g = m.globals[i];
            if (!g.tls || !glob_live[i] || g.zero != zero) continue;
            align_data(g.align);
            glob_addr[i] = data_addr + data.size();
            if (!zero && !tls_init_start) tls_init_start = glob_addr[i];
            if (g.zero) data.resize(data.size() + g.size, 0);
            else data.insert(data.end(), g.data.begin(), g.data.end());
        }
    align_data(tls_align);
    u64 tcb_addr = data_addr + data.size(), tls_size = tcb_addr - tls_start;
    u64 tls_init = tls_init_start ? tcb_addr - tls_init_start : 0;
    glob_addr[img.tcb] = tcb_addr;
    data.resize(data.size() + 64, 0);
    std::memcpy(data.data() + (tcb_addr - data_addr), &tcb_addr, 8);
    u64 tls_image = data_addr + data.size() - (tls_size - tls_init);
    data.resize(data.size() + tls_init, 0);
    usize bss = data.size();
    for (int big = 0; big < 2; ++big)
        for (usize i = 0; i < m.globals.size(); ++i) {
            auto& g = m.globals[i];
            if (!g.zero || g.tls || !glob_live[i] || (g.size >= (1u << 20)) != (big == 1)) continue;
            bss = (data_addr + bss + g.align - 1) / g.align * g.align - data_addr;
            glob_addr[i] = data_addr + bss;
            bss += g.size;
        }
    for (usize i = 0; i < m.globals.size(); ++i) {
        const auto& g = m.globals[i];
        if (g.zero || !glob_live[i]) continue;
        for (auto& r : g.relocs) {
            u64 v = (r.global_index >= 0 ? glob_addr[r.global_index] : str_addr[r.string_index])
                + u64(r.addend);
            std::memcpy(image_at(glob_addr[i]) + r.offset, &v, 8);
        }
    }
    if (tls_init)
        std::memcpy(data.data() + (tcb_addr + 64 - data_addr), data.data() + (tcb_addr - tls_init - data_addr), tls_init);
    for (usize i = 0; i < m.globals.size(); ++i)
        if (glob_live[i] && !m.globals[i].zero && m.globals[i].name == "__ftl_tls_info" && m.globals[i].size == 40) {
            u64 info[5] = {tls_image, tls_size, tcb_addr, tls_align, tls_init};
            std::memcpy(image_at(glob_addr[i]), info, 40);
            break;
        }
    static_assert(std::endian::native == std::endian::little, "patch32 stores the word's host bytes");
    auto patch32 = [&](u32 at, u32 v) { std::memcpy(img.code + at, &v, 4); };
    auto patch_or = [&](u32 at, u32 bits) {
        u32 w;
        std::memcpy(&w, img.code + at, 4);
        w |= bits;
        std::memcpy(img.code + at, &w, 4);
    };
    auto patch_i32 = [&](u32 at, i64 v, const char* what) {
        if (v != i32(v)) fatal("{} too large for 32-bit addressing", what);
        patch32(at, u32(v));
    };
    for (const Reloc& r : img.relocs) {
        switch (r.kind) {
            case RelocKind::A64Call26: {
                if (r.func->text_pos < 0 && r.func->undefined) break;
                if (r.func->text_pos < 0) fatal("internal: call to unemitted function '{}'", r.func->name);
                i64 off = r.func->text_pos - i64(r.at);
                if (off >= (i64{1} << 27) || off < -(i64{1} << 27)) fatal("text too large for a64 branches");
                patch_or(r.at, u32(off >> 2) & 0x3FFFFFF);
                break;
            }
            case RelocKind::A64MovAbs32:
            case RelocKind::A64MovTpOff32: {
                u64 addr = (r.is_string ? str_addr[r.index] : glob_addr[r.index]) + u64(r.addend);
                u32 v = r.kind == RelocKind::A64MovTpOff32 ? u32(addr - tcb_addr) : u32(addr);
                if (r.kind == RelocKind::A64MovAbs32 && addr > 0xffffffff) fatal("data segment too large for absolute addressing");
                patch_or(r.at, (v & 0xFFFF) << 5);
                patch_or(r.at + 4, (v >> 16) << 5);
                break;
            }
            case RelocKind::A64AdrPage21:
            case RelocKind::A64Lo12: {
                if constexpr (arch_info.arch != Arch::A64) break;
                u64 addr = glob_addr[r.index] + u64(r.addend);
                if (r.kind == RelocKind::A64AdrPage21) {
                    i64 pages = i64(addr >> 12) - i64((image_base + text_off + r.at) >> 12);
                    if (pages >= i64{1} << 20 || pages < -(i64{1} << 20)) fatal("data segment too far for adrp");
                    patch_or(r.at, u32(pages & 3) << 29 | (u32(pages >> 2) & 0x7FFFF) << 5);
                    break;
                }
                u32 w;
                std::memcpy(&w, img.code + r.at, 4);
                u32 scale = a64_lo12_scale(w);
                if (addr & ((1u << scale) - 1)) fatal("internal: a misaligned low-12 relocation");
                patch_or(r.at, u32((addr & 0xFFF) >> scale) << 10);
                break;
            }
            case RelocKind::CallRel32: {
                if (r.func->text_pos < 0 && r.func->undefined) break;
                if (r.func->text_pos < 0) fatal("internal: call to unemitted function '{}'", r.func->name);
                patch_i32(r.at, r.func->text_pos - i64(r.at + 4), "text");
                break;
            }
            case RelocKind::CallRel32Off:
                patch_i32(r.at, r.func->text_pos + r.addend - i64(r.at + 4), "text");
                break;
            case RelocKind::FuncAbs32:
            case RelocKind::TableAbs32: {
                i64 pos = r.kind == RelocKind::FuncAbs32 ? r.func->text_pos : r.func->table_pos;
                if (pos < 0) fatal("internal: table entry of unemitted function '{}'", r.func->name);
                patch_i32(r.at, i64(image_base + text_off + u64(pos)), "text");
                break;
            }
            case RelocKind::Abs32Code:
                patch_i32(r.at, i64(image_base + text_off + u64(r.addend)), "text");
                break;
            case RelocKind::TpOff32:
            case RelocKind::Rel32:
            case RelocKind::Abs32: {
                u64 addr = (r.is_string ? str_addr[r.index] : glob_addr[r.index]) + u64(r.addend);
                if (r.kind == RelocKind::Rel32) {
                    i64 rel = i64(addr - (image_base + text_off + r.at + 4));
                    if (rel != i32(rel))
                        fatal("static data too large: an object lies more than 2 GiB from the code (rip-relative "
                              "addressing of the small code model)");
                    patch32(r.at, u32(rel));
                    break;
                }
                if (r.kind == RelocKind::TpOff32) {
                    patch_i32(r.at, i64(addr - tcb_addr), "thread-local data");
                    break;
                }
                if (addr > 0x7fffffff) fatal("data segment too large for absolute addressing");
                patch32(r.at, u32(addr));
                break;
            }
        }
    }
#if defined(FTL_OS_WINDOWS)
    Vec<Pair<const char*, String>> debug;
    if (img.debug) debug = dwarf_sections(img, image_base + text_off, m, glob_addr);
    auto view = [](const void* p, usize n) { return StringView(static_cast<const char*>(p), n); };
    write_pe(path, img, m, image_base,
                    {{".text", image_base + text_off, view(img.code, img.code_size), img.code_size, 0x60000020},
                     {".rdata", ro_addr, view(ro.data(), ro.size()), ro.size(), 0x40000040},
                     {".data", data_addr, view(data.data(), data.size()), max<usize>(bss, 1), 0xC0000040}},
                    glob_addr, debug);
#else
    bool syms = img.debug || img.symbols || debug_env().syms != nullptr;
    Vec<u8> out(text_off, 0), tail;
    auto put = [&](usize at, auto... v) { ((std::memcpy(&out[at], &v, sizeof v), at += sizeof v), ...); };
    const u8 ident[16] = {0x7f, 'E', 'L', 'F', 2, 1, 1, 0};
    std::memcpy(out.data(), ident, 16);
    put(16, u16{2}, u16{arch_info.elf_machine}, u32{1}, u64{image_base + text_off}, u64{64});
    put(52, u16{64}, u16{56}, u16{4});
    constexpr u32 pt_load = 1, pt_gnu_stack = 0x6474e551, pf_x = 1, pf_w = 2, pf_r = 4;
    usize ph = 64;
    auto segment = [&](u32 type, u32 flags, u64 off, u64 addr, u64 file_size, u64 mem_size, u64 align) {
        put(ph, type, flags, off, addr, addr, file_size, mem_size, align);
        ph += 56;
    };
    segment(pt_load, pf_r | pf_x, 0, image_base, text_end, text_end, page);
    segment(pt_load, pf_r, ro_off, ro_addr, ro.size(), ro.size(), page);
    segment(pt_load, pf_r | pf_w, data_off, data_addr, data.size(), max<usize>(bss, 1), page);
    segment(pt_gnu_stack, pf_r | pf_w, 0, 0, 0, 0, 16);
    if (syms)
        append_symbols(out, tail, data_off + data.size(), img, m,
                       {text_off, data_off, data.size(), max<usize>(bss, data.size()), data_addr, ro_off,
                        ro.size(), ro_addr, &glob_addr, &glob_live});
    const u8 pad[16] = {};
    auto bytes = [](const void* p, usize n) { return StringView(static_cast<const char*>(p), n); };
    write_output_file(path,
                      {bytes(out.data(), out.size()), bytes(img.code, img.code_size), bytes(pad, ro_off - text_end),
                       bytes(ro.data(), ro.size()), bytes(pad, data_off - ro_off - ro.size()),
                       bytes(data.data(), data.size()), bytes(tail.data(), tail.size())},
                      true);
#endif
}

#if defined(FTL_OS_LINUX) && defined(FTL_ARCH_X64)
// A host linker owns process startup, TLS and shared library resolution. Keep the
// source-carrying -c format separate and reject code requiring a fixed address.
void write_native_object(const char* path, LinkImage& img, const IR::Module& m) {
    enum : u16 { Text = 1, Rodata, Data, Bss, Tdata, Tbss, RelaText, RelaData, EhFrame, RelaEhFrame,
                 ExceptTable, RelaExcept, Symtab, Strtab, Stack, Init, RelaInit, Shstrtab };
    // Optional initializer sections come before the COMDAT groups.
    const u16 group_start = m.native_init ? Shstrtab : Init;
    enum : u32 { Abs64 = 1, Pc32 = 2, Plt32 = 4, GotPcRel = 9, TlsGD = 19 };
    String text(reinterpret_cast<const char*>(img.code), img.code_size);
    String ro, rela, syms(24, '\0'), names(1, '\0'), sections(1, '\0');
    auto put = [](String& dst, auto... v) { (put_le(dst, v), ...); };
    auto align = [](String& dst, u64 n) { dst.append((-dst.size()) & (n - 1), '\0'); };
    auto symbol = [&](StringView name, u8 info, u16 section, u64 offset, u64 size = 0) {
        u32 id = u32(syms.size() / 24);
        u32 pos = 0;
        if (!name.empty()) {
            pos = u32(names.size());
            names += name;
            names += '\0';
        }
        put(syms, pos, info, u8{0}, section, offset, size);
        return id;
    };
    u32 text_sym = symbol("", 3, Text, 0);
    NativeEh eh;
    String frame = native_eh_frame(img, eh), frame_rela;
    u32 table_sym = eh.table.empty() ? 0 : symbol("", 3, ExceptTable, 0);
    u32 ro_sym = symbol("", 3, Rodata, 0);
    u32 data_sym = symbol("", 3, Data, 0);
    u32 bss_sym = symbol("", 3, Bss, 0);
    // Local callback definitions need their own symbol for GOT addressing.
    UnorderedMap<const IR::Function*, u32> callbacks;
    for (const auto& [id, fn] : m.native_callbacks) {
        if (fn->undefined || callbacks.contains(fn)
            || any_of(m.host_exports, [&](const auto& e) { return e.first == fn; })) continue;
        if (fn->text_pos < 0) fatal("missing local callback '{}'", fn->name);
        callbacks.emplace(fn, symbol(fn->name, 2, Text, u64(fn->text_pos), fn->text_size));
    }
    UnorderedMap<String, u32> external;
    // TLSGD needs an STT_TLS symbol, even for a file-local definition.
    String tdata;
    u64 tdata_align = 1, tbss_align = 1, tbss_size = 0;
    UnorderedMap<i32, u32> tls_syms;
    // Each inline local has its own COMDAT signature and storage section.
    // The static linker discards duplicate sections, and the GNU dynamic
    // loader resolves STB_GNU_UNIQUE symbols across shared objects.
    Vec<Pair<const Global*, u32>> local_groups;
    UnorderedMap<const Global*, String> inline_rela;
    u32 next_group = group_start;
    auto member_index = [&](const Global& g) {
        // Keep the relocation section in the same COMDAT group. Otherwise
        // the linker can retain fixups for a discarded inline definition.
        u32 member = next_group + 1;
        next_group += g.relocs.empty() ? 2 : 3;
        if (next_group + 1 >= 0xff00)
            fatal("--native-object: too many inline local sections");
        return u16(member);
    };
    for (const Reloc& r : img.relocs)
        if ((r.kind == RelocKind::CallRel32 || r.kind == RelocKind::CallRel32Off) && r.func->native_tls_index >= 0)
            tls_syms.emplace(r.func->native_tls_index, 0);
    auto place_tls = [&](bool pub) {
        for (usize i = 0; i < m.globals.size(); ++i) {
            const Global& g = m.globals[i];
            if (!g.tls || g.native_public != pub || ((!pub || g.native_import) && !tls_syms.contains(i32(i)))) continue;
            if (g.lazy_guard || !g.relocs.empty())
                fatal("--native-object: unsupported TLS initializer for '{}'", g.name);
            u16 section = 0;
            u64 offset = 0;
            if (g.native_inline_local) {
                section = member_index(g);
            } else if (!g.native_import) {
                if (g.zero) {
                    section = Tbss;
                    tbss_align = max<u64>(tbss_align, g.align);
                    offset = (tbss_size + g.align - 1) & ~(u64(g.align) - 1);
                    tbss_size = offset + g.size;
                } else {
                    section = Tdata;
                    tdata_align = max<u64>(tdata_align, g.align);
                    align(tdata, g.align);
                    offset = tdata.size();
                    tdata.append(reinterpret_cast<const char*>(g.data.data()), g.data.size());
                    tdata.resize(offset + g.size, '\0');
                }
            }
            u32 sym = symbol(g.name, g.native_inline_local ? 0xa6 : pub ? 0x16 : 6, section, offset, g.native_import ? 0 : g.size);
            if (g.native_inline_local) local_groups.push_back({&g, sym});
            tls_syms[i32(i)] = sym;
            if (pub && !external.emplace(g.name, sym).second)
                fatal("--native-object: duplicate symbol '{}'", g.name);
        }
    };
    place_tls(false);
    u32 first_global = u32(syms.size() / 24);
    place_tls(true);
    for (const auto& [fn, name] : m.host_exports) {
        if (fn->text_pos < 0 || external.contains(name))
            fatal("--native-object: missing or duplicate export '{}'", name);
        external.emplace(name, symbol(name, m.native_weak_exports.contains(name) ? 0x22 : 0x12, Text,
                                      u64(fn->text_pos), fn->text_size));
        if (!m.native_callbacks.empty()) callbacks.emplace(fn, external.at(name));
    }
    String data, data_rela;
    u64 ro_align = 1, data_align = 1, bss_align = 1, bss_size = 0;
    struct Address { u32 symbol; i64 offset; };
    UnorderedMap<i32, Address> placed;
    Vec<i32> fixups;
    auto place = [&](i32 index) -> Address {
        if (auto it = placed.find(index); it != placed.end()) return it->second;
        if (index < 0) {
            Address a{ro_sym, i64(ro.size())};
            ro += m.strings.at(~index);
            ro += '\0';
            placed.emplace(index, a);
            return a;
        }
        if (auto it = m.native_callbacks.find(index); it != m.native_callbacks.end()) {
            const auto* fn = it->second;
            if (!fn->undefined) return {callbacks.at(fn), 0};
            auto [pos, fresh] = external.try_emplace(fn->name, 0);
            if (fresh) pos->second = symbol(fn->name, fn->native_tls_import ? 0x22 : 0x12, 0, 0);
            return {pos->second, 0};
        }
        const Global& g = m.globals.at(index);
        if (g.tls || g.lazy_guard) fatal("--native-object: unsupported global '{}'", g.name);
        u16 section = 0;
        Address a{};
        if (g.native_public && !g.native_import && g.name.starts_with(".gomp_critical_user_")) {
            // Match GCC's common lock symbol across translation units.
            section = 0xfff2; // SHN_COMMON, st_value is the alignment.
            a.offset = g.align;
        } else if (g.native_inline_local) {
            if (!g.native_public || g.native_import)
                fatal("--native-object: unsupported inline static initializer for '{}'", g.name);
            section = member_index(g);
            if (!g.relocs.empty()) fixups.push_back(index);
        } else if (!g.native_import) {
            if (g.relocs.empty() && (g.readonly || contains(m.const_pool, index))) {
                section = Rodata;
                ro_align = max<u64>(ro_align, g.align);
                align(ro, g.align);
                a = {ro_sym, i64(ro.size())};
            } else if (g.zero && g.relocs.empty()) {
                section = Bss;
                bss_align = max<u64>(bss_align, g.align);
                bss_size = (bss_size + g.align - 1) & ~(u64(g.align) - 1);
                a = {bss_sym, i64(bss_size)};
                bss_size += g.size;
            } else {
                section = Data;
                data_align = max<u64>(data_align, g.align);
                align(data, g.align);
                a = {data_sym, i64(data.size())};
                if (!g.relocs.empty()) fixups.push_back(index);
            }
            if (section != Bss) {
                String& dst = section == Data ? data : ro;
                if (!g.data.empty()) dst.append(reinterpret_cast<const char*>(g.data.data()), g.data.size());
                dst.resize(usize(a.offset) + g.size, '\0');
            }
        }
        if (g.native_public) {
            if (external.contains(g.name)) fatal("--native-object: duplicate symbol '{}'", g.name);
            u8 binding = m.native_weak_exports.contains(g.name) ? 0x21 : g.native_inline_local ? 0xa1 : 0x11;
            a.symbol = symbol(g.name, binding, section, a.offset, g.native_import ? 0 : g.size);
            if (g.native_inline_local) local_groups.push_back({&g, a.symbol});
            external.emplace(g.name, a.symbol);
        }
        placed.emplace(index, a);
        return a;
    };
    // A data-only object still needs to export all its definitions.
    for (usize i = 0; i < m.globals.size(); ++i)
        if (m.globals[i].native_public && !m.globals[i].native_import && !m.globals[i].tls) place(i32(i));
    for (const Reloc& r : img.relocs) {
        u32 sym, kind = Pc32;
        i64 addend = r.addend - 4;
        if (r.kind == RelocKind::CallRel32 || r.kind == RelocKind::CallRel32Off) {
            if (r.func->undefined) {
                if (r.func->native_tls_index >= 0) {
                    u32 id = tls_syms.at(r.func->native_tls_index);
                    if (!id || r.at < 8) fatal("--native-object: invalid TLS descriptor");
                    put(rela, u64(r.at - 8), (u64(id) << 32) | TlsGD, i64{-4});
                }
                auto [it, fresh] = external.try_emplace(r.func->name, 0);
                if (fresh) it->second = symbol(r.func->name, r.func->native_tls_import ? 0x22 : 0x12, 0, 0);
                sym = it->second;
                kind = Plt32;
            } else {
                if (r.func->text_pos < 0) fatal("--native-object: missing callee '{}'", r.func->name);
                sym = text_sym;
                addend += r.func->text_pos;
            }
        } else if (r.kind == RelocKind::Rel32 && !r.is_string && m.native_workers.contains(r.index)) {
            const auto* worker = m.native_workers.at(r.index);
            if (worker->text_pos < 0) fatal("missing OpenMP worker");
            sym = text_sym;
            addend += worker->text_pos;
        } else if (r.kind == RelocKind::Rel32) {
            Address a = place(r.is_string ? ~r.index : r.index);
            sym = a.symbol;
            if (!r.is_string && (m.globals.at(r.index).native_public || m.native_callbacks.contains(r.index))) kind = GotPcRel;
            else addend += a.offset;
        } else {
            fatal("--native-object: unsupported relocation kind {} at text offset {} (absolute address, TLS or indirect call)",
                  int(r.kind), r.at);
        }
        std::memset(text.data() + r.at, 0, 4);
        put(rela, u64(r.at), (u64(sym) << 32) | kind, addend);
    }
    // An initializer can reference an as-yet unplaced local, even cyclically.
    for (usize i = 0; i < fixups.size(); ++i) {
        i32 k = fixups[i];
        const Global& g = m.globals.at(k);
        u64 base = u64(placed.at(k).offset);
        for (const auto& r : g.relocs) {
            if (u64(r.offset) + 8 > g.size || (r.global_index < 0 && r.string_index < 0))
                fatal("--native-object: unsupported data relocation in '{}'", g.name);
            Address a = place(r.global_index < 0 ? ~r.string_index : r.global_index);
            i64 add = r.addend;
            if (r.global_index < 0 || !m.globals.at(r.global_index).native_public) add += a.offset;
            if (!g.native_inline_local) std::memset(data.data() + base + r.offset, 0, 8);
            String& fixup = g.native_inline_local ? inline_rela[&g] : data_rela;
            put(fixup, base + r.offset, (u64(a.symbol) << 32) | Abs64, add);
        }
    }
    // Linkers consume .eh_frame relocations in section order.
    if (eh.personality) {
        u32 personality = symbol("__gxx_personality_v0", 0x12, 0, 0);
        data_align = max<u64>(data_align, 8);
        align(data, 8);
        put(frame_rela, u64(eh.personality), (u64(data_sym) << 32) | Pc32, i64(data.size()));
        put(data_rela, u64(data.size()), (u64(personality) << 32) | Abs64, i64{0});
        put(data, u64{0});
    }
    for (auto [at, pos, table] : eh.refs)
        put(frame_rela, u64(at), (u64(table ? table_sym : text_sym) << 32) | Pc32, i64(pos));
    String except_rela;
    for (auto [at, type] : eh.types) {
        String rtti = "_ZTI";
        if (type >= native_std_exception_base) {
            usize i = type - native_std_exception_base;
            if (i >= std::size(native_std_exceptions)) fatal("invalid standard exception type");
            StringView name = native_std_exceptions[i];
            rtti += "St" + std::to_string(name.size()) + String(name);
        } else rtti += char(type);
        auto [it, fresh] = external.try_emplace(rtti, 0);
        if (fresh) it->second = symbol(rtti, 0x11, 0, 0);
        put(except_rela, u64(at), (u64(it->second) << 32) | GotPcRel, i64{0});
    }
    String out("\x7f" "ELF\x02\x01\x01", 7);
    out.resize(16, '\0');
    if (!local_groups.empty()) out[7] = 3; // ELFOSABI_GNU
    u16 shstrtab = u16(next_group);
    put(out, u16{1}, u16{62}, u32{1}, u64{0}, u64{0}, u64{0}, u32{0},
        u16{64}, u16{0}, u16{0}, u16{64}, u16(shstrtab + 1), shstrtab);
    String headers(64, '\0');
    auto section = [&](const char* name, const String& data, u32 type, u64 flags, u64 alignment,
                       u32 link = 0, u32 info = 0, u64 entry = 0, u64 nobits = 0) {
        u32 pos = u32(sections.size());
        sections += name;
        sections += '\0';
        align(out, alignment);
        put(headers, pos, type, flags, u64{0}, u64(out.size()), type == 8 ? nobits : u64(data.size()), link, info, alignment, entry);
        out += data;
    };
    section(".text", text, 1, 6, img.code_align);
    section(".rodata", ro, 1, 2, ro_align);
    section(".data", data, 1, 3, data_align);
    section(".bss", "", 8, 3, bss_align, 0, 0, 0, bss_size);
    section(".tdata", tdata, 1, 0x403, tdata_align);
    section(".tbss", "", 8, 0x403, tbss_align, 0, 0, 0, tbss_size);
    section(".rela.text", rela, 4, 0x40, 8, Symtab, Text, 24);
    section(".rela.data", data_rela, 4, 0x40, 8, Symtab, Data, 24);
    section(".eh_frame", frame, 1, 2, 8);
    section(".rela.eh_frame", frame_rela, 4, 0x40, 8, Symtab, EhFrame, 24);
    section(".gcc_except_table", eh.table, 1, 2, 1);
    section(".rela.gcc_except_table", except_rela, 4, 0x40, 8, Symtab, ExceptTable, 24);
    section(".symtab", syms, 2, 0, 8, Strtab, first_global, 24);
    section(".strtab", names, 3, 0, 1);
    section(".note.GNU-stack", "", 1, 0, 1);
    if (m.native_init) {
        if (m.native_init->text_pos < 0) fatal("--native-object: missing initializer");
        String init_rela;
        u32 sym = text_sym;
        for (const auto& [fn, name] : m.host_exports)
            if (fn == m.native_init) sym = external.at(name);
        put(init_rela, u64{0}, (u64(sym) << 32) | Abs64, sym == text_sym ? i64(m.native_init->text_pos) : i64{0});
        section(".init_array", String(8, '\0'), 14, 3, 8, 0, 0, 8);
        section(".rela.init_array", init_rela, 4, 0x40, 8, Symtab, Init, 24);
    }
    for (auto [g, sym] : local_groups) {
        String group;
        u32 member = u32(headers.size() / 64 + 1);
        put(group, u32{1}, member); // GRP_COMDAT, member index
        if (!g->relocs.empty()) put(group, member + 1);
        section(".group", group, 17, 0, 4, Symtab, sym, 4);
        u64 flags = g->tls ? 0x603 : 0x203; // ALLOC | WRITE | GROUP, optionally TLS
        if (g->zero) {
            section(((g->tls ? ".tbss." : ".bss.") + g->name).c_str(), "", 8, flags, g->align, 0, 0, 0, g->size);
        } else {
            String image(reinterpret_cast<const char*>(g->data.data()), g->data.size());
            image.resize(g->size, '\0');
            for (const auto& r : g->relocs) std::memset(image.data() + r.offset, 0, 8);
            bool rtti = m.native_weak_exports.contains(g->name);
            String prefix = g->tls ? ".tdata." : !rtti ? ".data." : g->relocs.empty() ? ".rodata." : ".data.rel.ro.";
            if (rtti && g->relocs.empty()) flags &= ~u64(1);
            section((prefix + g->name).c_str(), image, 1, flags, g->align);
            if (!g->relocs.empty())
                section((".rela" + prefix + g->name).c_str(), inline_rela.at(g), 4, 0x240, 8, Symtab, member, 24);
        }
    }
    section(".shstrtab", sections, 3, 0, 1);
    align(out, 8);
    u64 shoff = out.size();
    std::memcpy(out.data() + 40, &shoff, 8);
    write_output_file(path, {out, headers}, false);
}
#endif

String object_file(const String& payload) {
    const char shstr[] = "\0.ftlc.tu\0.shstrtab";
    u64 data = 64, strtab = data + payload.size(), shoff = (strtab + sizeof shstr + 7) & ~u64{7};
    String out;
    out.reserve(shoff + 3 * 64);
    auto put = [&](auto... v) { (put_le(out, v), ...); };
    out +=
        "\x7f"
        "ELF";
    out += '\x02', out += '\x01', out += '\x01', out += '\0';
    out.append(8, '\0');
    put(u16{1}, u16{arch_info.elf_machine}, u32{1}, u64{0}, u64{0}, shoff, u32{0});
    put(u16{64}, u16{0}, u16{0}, u16{64}, u16{3}, u16{2});
    out += payload;
    out.append(shstr, sizeof shstr);
    out.append(shoff - out.size(), '\0');
    auto section = [&](u32 name, u32 type, u64 off, u64 size) {
        put(name, type, u64{0}, u64{0}, off, size, u32{0}, u32{0}, u64{1}, u64{0});
    };
    out.append(64, '\0');
    section(1, 1, data, payload.size());
    section(10, 3, strtab, sizeof shstr);
    return out;
}

StringView object_unit_section(StringView o) {
    if (o.size() < 64
        || !o.starts_with("\x7f"
                          "ELF")
        || get_le<u16>(o, 16) != 1)
        return {};
    u64 shoff = get_le<u64>(o, 40);
    u16 shnum = get_le<u16>(o, 60), shstrndx = get_le<u16>(o, 62);
    if (shoff > o.size() || u64{shnum} * 64 > o.size() - shoff || shstrndx >= shnum) return {};
    auto sh = [&](u32 k, u32 field) { return shoff + u64{k} * 64 + field; };
    u64 str_off = get_le<u64>(o, sh(shstrndx, 24));
    for (u32 k = 1; k < shnum; ++k) {
        u64 name = str_off + get_le<u32>(o, sh(k, 0)), off = get_le<u64>(o, sh(k, 24)),
            size = get_le<u64>(o, sh(k, 32));
        if (name < o.size() && o.substr(name).starts_with(StringView(".ftlc.tu\0", 9)) && off <= o.size()
            && size <= o.size() - off)
            return o.substr(off, size);
    }
    return {};
}

}
