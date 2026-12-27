// MIT License, see LICENSE
// Included by main.cpp after the unit I/O helpers.
namespace {
using namespace Ftl;

// Store preprocessed declarations, never the macro table or the source
// of an ordinary function body. Each object is generated independently.
struct NativeModules {
    const Options& opt;
    Vec<String>& deps;
    String owner;
    struct Fragment { bool visible, global; String text; };
    Vec<Fragment> fragments;
    bool interface = false, partition = false, private_fragment = false;
    struct Edge { String name, fingerprint; bool exported; };
    Vec<Edge> edges;
    UnorderedMap<String, String> loaded;
    StringSet active, implementation_parts;
    UnorderedMap<String, String> validated;
    struct Section { String name; usize begin, end; };
    Vec<Section> sections;
    UnorderedMap<String, Vec<u32>> imports, exports;
    static u32 private_scope(const String& name) { return interner().intern("<module:" + name + ">"); }
    UnorderedMap<u32, String> imported_lines;
    UnorderedSet<u32> global_lines;
    String header_tokens, header_macros;
    StringSet loaded_headers;
    UnorderedMap<u32, String> header_imports;
    u32 last_line = 0, first_owned = 0;
    static inline NativeModules* current = nullptr;

    void activate() {
        current = this;
        if (!sections.empty()) parse_setup.native_module_dependency = [](SrcLoc at, u32 scope) {
            auto it = current->imported_lines.find(at.line);
            if (it == current->imported_lines.end()) return false;
            auto deps = current->imports.find(it->second);
            return deps != current->imports.end() && contains(deps->second, scope);
        };
        if (!sections.empty()) parse_setup.native_module_visible = [](SrcLoc use, SrcLoc decl) {
            auto from = current->imported_lines.find(use.line), to = current->imported_lines.find(decl.line);
            if (from == current->imported_lines.end() || to == current->imported_lines.end()) return false;
            return from->second == to->second || parse_setup.native_module_dependency(use, private_scope(to->second));
        };
        parse_setup.native_module_imported = [](SrcLoc at) {
            return current->imported_lines.contains(at.line);
        };
        parse_setup.native_module_at = [](SrcLoc at) -> StringView {
            if (current->global_lines.contains(at.line)) return {};
            auto it = current->imported_lines.find(at.line);
            if (it != current->imported_lines.end()) return it->second;
            if (current->first_owned && at.line >= current->first_owned) return current->owner;
            return {};
        };
    }
    void deactivate() {
        current = nullptr;
        parse_setup.native_module_at = nullptr;
        parse_setup.native_module_imported = nullptr;
        parse_setup.native_module_dependency = nullptr;
        parse_setup.native_module_visible = nullptr;
    }

    String path(const String& name) const {
        if (auto it = opt.module_paths.find(name); it != opt.module_paths.end()) return it->second;
        return opt.module_dir + "/" + name + ".fmi";
    }
    String format() const {
        return "ftlc-interface 1 " + target_name() + (opt.cxx26 ? " 26 " : " 23 ")
             + std::to_string(opt.contracts) + " " + std::to_string(int(opt.x87_long_double))
             + (opt.gnu_vector_abi ? " gnu-vector" : "")
             + (opt.reflection ? " r" : " -") + (opt.gnu_string_abi ? " gnu-string" : "")
             + (opt.link.unsigned_char ? " u\n" : " s\n");
    }
    static bool valid(StringView name) {
        if (name.empty()) return false;
        bool start = true, part = false;
        for (char c : name) {
            if (c == '.' || c == ':') {
                if (start || (c == ':' && part)) return false;
                part |= c == ':';
                start = true;
            } else {
                if (!(c == '_' || (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z')
                      || (!start && c >= '0' && c <= '9'))) return false;
                start = false;
            }
        }
        return !start;
    }

    String header_path(const String& file) const {
        return opt.module_dir + "/header-" + std::to_string(fnv1a(file)) + ".fmi";
    }
    String output_path() const {
        if (!opt.module_output.empty()) return opt.module_output;
        return opt.header_unit ? header_path(canonical_path(opt.input)) : path(owner);
    }
    void check_paths() const {
        if (opt.syntax_only && !opt.header_unit) return;
        auto destination = [](const String& file) {
            usize start = file.rfind('/') + 1;
            return canonical_path(start ? file.substr(0, start) : ".") + "/" + file.substr(start);
        };
        auto same = [&](const String& a, const String& b) {
            if (a.empty() || b.empty()) return false;
            if (a == b || destination(a) == destination(b)) return true;
            struct stat x{}, y{};
            return !stat(a.c_str(), &x) && !stat(b.c_str(), &y) && x.st_dev == y.st_dev && x.st_ino == y.st_ino;
        };
        String file = (interface || partition || opt.header_unit) ? output_path() : String{};
        if (same(file, opt.output) || same(file, opt.input) || same(file, opt.dep_file))
            fatal("module interface output '{}' conflicts with another input or output", file);
        for (const String& dep : deps)
            if (same(file, dep) || same(opt.output, dep) || same(opt.dep_file, dep))
                fatal("output conflicts with dependency '{}'", dep);
    }
    void publish() const {
        if (!interface && !partition && !opt.header_unit) return;
        String data = format();
        if (opt.header_unit) {
            put_field(data, "header", canonical_path(opt.input));
            put_field(data, "tokens", header_tokens);
            put_field(data, "macros", header_macros);
        } else {
            put_field(data, "name", owner);
            put_field(data, "kind", interface ? "interface" : "partition");
        }
        for (const Edge& edge : edges)
            put_field(data, edge.exported ? "export" : "import", edge.name + " " + edge.fingerprint);
        for (const Fragment& part : fragments)
            put_field(data, part.global ? "global" : part.visible ? "api" : "internal", part.text);
        put_field(data, "end", std::to_string(fnv1a(data)));
        String file = output_path();
        if (int e = write_file_atomically(file, data, true))
            fatal("cannot publish module interface '{}': {}", file, std::strerror(e));
    }

    static StringView field_text(StringView& in, StringView key, auto bad) {
        if (!in.starts_with(key) || in.size() <= key.size() || in[key.size()] != ' ') bad();
        in.remove_prefix(key.size() + 1);
        usize n = 0, digits = 0;
        while (!in.empty() && in.front() >= '0' && in.front() <= '9') {
            if (++digits > 10) bad();
            n = n * 10 + (in.front() - '0');
            in.remove_prefix(1);
        }
        if (!digits || in.size() < n + 2 || in.front() != '\n' || in[n+1] != '\n') bad();
        StringView text = in.substr(1, n);
        in.remove_prefix(n + 2);
        return text;
    }
    String import_header(StringView name, bool angle, StringView source, SrcLoc at) {
        if (opt.header_unit) fatal(at, "nested header unit imports are unsupported");
        if (source.empty()) source = opt.input;
        IncludeFiles search{opt.include_dirs, opt.quote_count};
        String resolved = search.resolve_include(name, angle, String(source.substr(0, source.rfind('/') + 1)));
        if (resolved.empty()) fatal(at, "cannot find header unit '{}'", name);
        String id = canonical_path(resolved);
        if (header_imports.contains(at.line)) fatal(at, "multiple header imports on a single line");
        String& tokens = header_imports[at.line];
        if (!loaded_headers.insert(id).second) return {};
        String file = header_path(id);
        if (auto it = opt.module_paths.find(String(name)); it != opt.module_paths.end()) file = it->second;
        if (!file_exists(file)) fatal(at, "header unit '{}' requires a compiled interface '{}'", name, file);
        if (!contains(deps, file)) deps.push_back(file);
        String data = read_file(file.c_str()), header = format();
        StringView in(data);
        auto bad = [&] { fatal(at, "invalid or incompatible header unit '{}' for '{}'", file, name); };
        if (!in.starts_with(header)) bad();
        in.remove_prefix(header.size());
        if (field_text(in, "header", bad) != id) bad();
        tokens = field_text(in, "tokens", bad);
        String defs(field_text(in, "macros", bad));
        usize size = data.size() - in.size();
        if (field_text(in, "end", bad) != std::to_string(fnv1a(StringView(data).substr(0, size))) || !in.empty()) bad();
        return defs;
    }

    // All dependencies participate in invalidation. A private import is
    // reachable from the exporting template, never by an ordinary lookup
    // in the importing source.
    String load(const String& name, LexResult& lx, Vec<Token>& out, bool expose,
                bool reexport, SrcLoc at) {
        if (!valid(name) || (name == owner && (interface || partition)))
            fatal(at, "invalid or cyclic module import '{}'", name);
        if (reexport && implementation_parts.contains(name))
            fatal(at, "cannot re-export an implementation partition");
        if (auto it = loaded.find(name); it != loaded.end()) return it->second;
        if (!expose)
            if (auto it = validated.find(name); it != validated.end()) return it->second;
        if (active.size() >= 128 || !active.insert(name).second)
            fatal(at, "cyclic or too deep module dependency on '{}'", name);
        String file = path(name);
        if (!file_exists(file)) fatal(at, "module '{}' requires a compiled interface '{}'", name, file);
        if (!contains(deps, file)) deps.push_back(file);
        String data = read_file(file.c_str());
        StringView in(data);
        auto bad = [&] { fatal(at, "invalid or incompatible module interface '{}' for '{}'", file, name); };
        String header = format();
        if (!in.starts_with(header)) bad();
        in.remove_prefix(header.size());
        auto field = [&](StringView key) { return field_text(in, key, bad); };
        if (field("name") != name) bad();
        StringView kind = field("kind");
        if (kind != "interface" && kind != "partition") bad();
        if (kind == "partition") implementation_parts.insert(name);
        if (kind == "partition" && reexport) fatal(at, "cannot re-export an implementation partition");
        while (in.starts_with("import ") || in.starts_with("export ")) {
            bool visible = in.starts_with("export ");
            StringView edge = field(visible ? "export" : "import");
            usize sep = edge.find(' ');
            if (sep == StringView::npos) bad();
            String dep(edge.substr(0, sep));
            if (load(dep, lx, out, expose && visible, visible, at) != edge.substr(sep + 1))
                fatal(at, "stale module '{}': rebuild after changing '{}'", name, dep);
            if (!validated.contains(name)) {
                auto add = [&](Vec<u32>& dst) {
                    dst.push_back(private_scope(dep));
                    if (auto it = exports.find(dep); it != exports.end())
                        for (u32 s : it->second) if (!contains(dst, s)) dst.push_back(s);
                };
                add(imports[name]);
                if (visible) add(exports[name]);
            }
        }
        String digest = std::to_string(fnv1a(data));
        auto [prior, fresh] = validated.emplace(name, digest);
        if (!fresh && prior->second != digest) fatal(at, "module '{}' changed during compilation", name);
        if (expose) loaded.emplace(name, digest);
        bool same_module = !owner.empty() && name.substr(0, name.find(':')) == owner.substr(0, owner.find(':'));
        // Keep declaration order, including unexported declarations used
        // in template definitions. Only an implementation sees them directly.
        String local = "#" + name;
        if (fresh && !same_module) imports[name].push_back(private_scope(local));
        String gmf = "!" + name;
        while (in.starts_with("api ") || in.starts_with("internal ") || in.starts_with("global ")) {
            bool api = in.starts_with("api ");
            bool global = in.starts_with("global ");
            StringView part = field(global ? "global" : api ? "api" : "internal");
            if (!fresh || part.empty()) continue;
            if (global) imports[name].push_back(private_scope(gmf));
            usize before = out.size();
            lex_source(part.data(), part.data()+part.size(), {last_line+1, 1}, lx, out);
            for (usize i = before; i < out.size(); ++i) {
                last_line = max(last_line, out[i].line);
                imported_lines.try_emplace(out[i].line, name);
                if (global) global_lines.insert(out[i].line);
            }
            lx.pasted_name = true;
            if (before != out.size() && (global || (api ? !expose : !same_module)))
                sections.push_back({global ? gmf : api ? name : local, before, out.size()});
        }
        usize size = data.size() - in.size();
        if (field("end") != std::to_string(fnv1a(StringView(data).substr(0, size))) || !in.empty()) bad();
        active.erase(name);
        return digest;
    }

    void process(LexResult& lx, usize base) {
        const Vec<Token>& ts = lx.tokens;
        Vec<Token> out;
        for (usize k = base; k < ts.size(); ++k) last_line = max(last_line, ts[k].line);
        auto tok = [&](usize k) { return k < ts.size() ? ts[k].kind : Tok::Eof; };
        auto word = [&](usize k) -> StringView {
            return tok(k) == Tok::Ident ? interner().name(ts[k].sym) : StringView{};
        };
        auto append = [&](String& s, usize a, usize b) {
            for (; a < b; ++a) {
                if (ts[a].kind == Tok::EmbedLit || ts[a].kind == Tok::PluginLit)
                    fatal(ts[a].loc(), "unsupported module interface literal");
                s += spell_token(lx, ts[a]);
                s += ' ';
            }
        };
        auto close = [&](usize k) {
            int depth = 1;
            usize j = k + 1;
            while (depth && tok(j) != Tok::Eof) depth += nesting(tok(j++));
            if (depth) fatal(ts[k].loc(), "unclosed module declaration");
            return j;
        };
        auto dotted = [&](usize& i) {
            String name;
            if (word(i).empty()) fatal(ts[i-1].loc(), "expected a named module");
            name += word(i++);
            while (tok(i) == Tok::Dot) {
                if (word(++i).empty()) fatal(ts[i-1].loc(), "expected module name component");
                name += '.';
                name += word(i++);
            }
            return name;
        };
        bool fragment = false, seen_decl = false, imports_done = false;
        String prefix, suffix;
        auto declarations = [&](auto&& self, usize i, usize end, bool exported, bool top) -> void {
            while (i < end && tok(i) != Tok::Eof) {
                usize start = i;
                bool exp = word(i) == "export";
                if (exp) ++i;
                bool decl = word(i) == "module";
                if (top && (decl || word(i) == "import") && tok(i+1) != Tok::LParen) {
                    SrcLoc loc = ts[start].loc();
                    if (opt.header_unit) fatal(loc, "module directives in a header unit are unsupported");
                    ++i;
                    if (!decl && tok(i) == Tok::Semi && header_imports.contains(loc.line)) {
                        if (exp || !owner.empty() || fragment)
                            fatal(loc, "header unit imports in a named module are unsupported");
                        const String& part = header_imports.at(loc.line);
                        usize before = out.size();
                        lex_source(part.data(), part.data()+part.size(), {last_line+1, 1}, lx, out);
                        for (usize k = before; k < out.size(); ++k) last_line = max(last_line, out[k].line);
                        lx.pasted_name = true;
                        ++i;
                        continue;
                    }
                    if (decl && tok(i) == Tok::Semi) {
                        if (exp || fragment || !owner.empty() || seen_decl) fatal(loc, "misplaced global module fragment");
                        fragment = true;
                        ++i;
                        continue;
                    }
                    if (decl && tok(i) == Tok::Colon && word(i+1) == "private" && tok(i+2) == Tok::Semi) {
                        if (exp || !interface || partition || private_fragment) fatal(loc, "invalid private module fragment");
                        private_fragment = true;
                        i += 3;
                        continue;
                    }
                    bool relative = !decl && tok(i) == Tok::Colon;
                    if (relative && owner.empty()) fatal(loc, "partition import outside a named module");
                    String name = relative ? owner.substr(0, owner.find(':')) : dotted(i);
                    if (tok(i) == Tok::Colon) {
                        if (!decl && !relative) fatal(loc, "use :partition for a partition import");
                        ++i;
                        name += ":" + dotted(i);
                    }
                    if (!valid(name) || tok(i) != Tok::Semi) fatal(loc, "unsupported named module directive");
                    ++i;
                    if (decl) {
                        if (!owner.empty() || (seen_decl && !fragment)) fatal(loc, "misplaced module declaration");
                        owner = name;
                        interface = exp;
                        partition = name.find(':') != String::npos;
                        first_owned = ts[i-1].line;
                        // Includes can use logical lines beyond first_owned.
                        // Attachment follows token order, not file numbering.
                        if (fragment)
                            for (usize k = base; k < start; ++k)
                                if (ts[k].line > first_owned) global_lines.insert(ts[k].line);
                        if (!exp && !partition) load(name, lx, out, true, false, loc);
                    } else {
                        if (exp && (!interface || private_fragment)) fatal(loc, "export import outside an interface");
                        if (imports_done && !owner.empty()) fatal(loc, "import follows a module declaration sequence");
                        if (name == "std" || name == "std.compat") {
                            out.insert(out.end(), ts.begin()+start+usize(exp), ts.begin()+i);
                        } else {
                            String hash = load(name, lx, out, true, exp, loc);
                            edges.push_back({name, hash, exp});
                        }
                    }
                    continue;
                }
                if (exp && (!interface || private_fragment || exported))
                    fatal(ts[start].loc(), "invalid export outside the module interface");
                if (exp && tok(i) == Tok::LBrace) {
                    usize next = close(i);
                    self(self, i+1, next-1, true, false);
                    i = next;
                    continue;
                }
                seen_decl = true;
                imports_done |= !owner.empty();
                // Walk complete declarations, not individual semicolons in
                // function bodies, aggregate definitions or template arguments.
                usize begin = i, body = 0;
                bool ns = tok(i) == Tok::KwNamespace || (tok(i) == Tok::KwInline && tok(i+1) == Tok::KwNamespace)
                       || (tok(i) == Tok::KwExtern && tok(i+1) == Tok::StrLit && tok(i+2) == Tok::LBrace);
                bool qualified = false;
                bool keep = tok(i) == Tok::KwTemplate, function = false, assigned = false;
                bool visible = exported || exp;
                bool global = fragment && owner.empty();
                bool record = global || (!owner.empty() && (interface || partition) && !private_fragment);
                bool block = false;
                while (i < end && tok(i) != Tok::Eof) {
                    Tok k = tok(i);
                    if (k == Tok::Semi) { ++i; break; }
                    if (k == Tok::RBrace) fatal(ts[i].loc(), "unexpected '}' in module unit");
                    if (k == Tok::KwConstexpr || k == Tok::KwInline || word(i) == "consteval") keep = true;
                    if (k == Tok::Assign) assigned = true;
                    if (k == Tok::LParen && !assigned) {
                        if (!function && i >= begin+2 && tok(i-2) == Tok::ColonColon) qualified = true;
                        function = true;
                    }
                    if (!opens(k)) { ++i; continue; }
                    usize next = close(i);
                    if (k == Tok::LBrace && ns) {
                        out.insert(out.end(), ts.begin()+begin, ts.begin()+i+1);
                        usize a = prefix.size(), h = suffix.size();
                        if (record) append(prefix, begin, i+1), suffix += "} ";
                        self(self, i+1, next-1, visible, false);
                        prefix.resize(a);
                        suffix.resize(h);
                        out.push_back(ts[next-1]);
                        block = true;
                        i = next;
                        break;
                    }
                    if (k == Tok::LBrace && function && !assigned) {
                        body = i;
                        i = next;
                        break;
                    }
                    i = next;
                }
                if (block) continue;
                if (opt.header_unit && body && !keep && tok(begin) != Tok::KwStatic)
                    fatal(ts[begin].loc(), "non-inline function definition in a header unit is unsupported");
                out.insert(out.end(), ts.begin()+begin, ts.begin()+i);
                if (!record || tok(begin) == Tok::KwStatic || word(begin) == "static_assert") continue;
                // Qualified definitions already have a declaration.
                if (body && !keep && qualified) continue;
                if (fragments.empty() || fragments.back().visible != visible || fragments.back().global != global)
                    fragments.push_back({visible, global, {}});
                String& dest = fragments.back().text;
                dest += prefix;
                if (body && !keep) {
                    append(dest, begin, body);
                    dest += "; ";
                } else append(dest, begin, i);
                dest += suffix;
            }
        };
        declarations(declarations, base, ts.size(), false, true);
        // Wrap once after all explicit imports are known. A later direct
        // import promotes the same declarations, never a second copy.
        if (!sections.empty()) {
            Vec<Token> scoped;
            usize cursor = 0;
            for (const Section& section : sections) {
                if (loaded.contains(section.name)) continue;
                scoped.insert(scoped.end(), out.begin()+cursor, out.begin()+section.begin);
                lex_code("namespace _ {", out[section.begin].loc(), lx, scoped);
                scoped[scoped.size()-2].sym = private_scope(section.name);
                scoped.insert(scoped.end(), out.begin()+section.begin, out.begin()+section.end);
                lex_code("}", out[section.begin].loc(), lx, scoped);
                cursor = section.end;
            }
            scoped.insert(scoped.end(), out.begin()+cursor, out.end());
            out.swap(scoped);
        }
        if (fragment && owner.empty()) fatal("global module fragment without a named module");
        if (opt.header_unit) {
            append(header_tokens, base, ts.size() - usize(!ts.empty() && ts.back().kind == Tok::Eof));
            header_macros = macro_definitions(lx);
        } else if (interface || partition) {
            // Dynamic initialization is rejected by the native frontend.
            // Publish the ABI entry even for declaration-only interfaces.
            String init = "extern \"C\" void _ZGI" + itanium_module(owner, true) + "() {}";
            lex_code(init, {last_line+1, 1}, lx, out);
        } else if (!opt.module_output.empty()) fatal("-fmodule-output requires a module interface or partition");
        check_paths();
        if (!ts.empty() && ts.back().kind == Tok::Eof) out.push_back(ts.back());
        lx.tokens.resize(base);
        lx.tokens.insert(lx.tokens.end(), out.begin(), out.end());
    }
};
}
