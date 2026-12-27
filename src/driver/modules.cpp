// MIT License, see LICENSE
// Included by main.cpp after the unit I/O helpers.
namespace {
using namespace Ftl;

// Store preprocessed declarations for import. A two-phase build also keeps
// the provider's preprocessed tokens for separate native code generation.
struct NativeModules {
    const Options& opt;
    Vec<String>& deps;
    String owner;
    struct Fragment { bool visible, global, local, definition; String text; };
    Vec<Fragment> fragments;
    bool interface = false, partition = false, private_fragment = false;
    struct Edge { String name, fingerprint; bool exported; String before; };
    Vec<Edge> edges;
    Vec<String> initializers;
    String precompiled_tokens, expected_module;
    Vec<Edge> expected_edges;
    String omp;
    UnorderedMap<String, String> loaded;
    StringSet active, implementation_parts;
    UnorderedMap<String, String> validated;
    struct Section { String name; usize begin, end; };
    Vec<Section> sections;
    UnorderedMap<String, Vec<u32>> imports, exports;
    // Header units have no ELF initializer of their own. Keep the ordered
    // list of named imports that must be initialized by their importer.
    UnorderedMap<String, Vec<String>> header_initializers;
    // 0: no library import, 1: std, 2: std.compat or explicit C headers.
    // Keep the provider's lookup context separate from its public imports.
    struct LibraryView { unsigned local = 0, visible = 0; };
    LibraryView library;
    UnorderedMap<String, LibraryView> library_views;
    u32 standard_line = 0, compat_line = 0;
    void import_library(unsigned view, bool exported, u32 line) {
        library.local = max(library.local, view);
        if (exported) library.visible = max(library.visible, view);
        if (view == 1 && !standard_line) standard_line = line;
        if (view == 2 && !compat_line) compat_line = line;
    }
    static u32 private_scope(const String& name) { return interner().intern("<module:" + name + ">"); }
    static bool same_primary(StringView a, StringView b) {
        return !a.empty() && a.substr(0, a.find(':')) == b.substr(0, b.find(':'));
    }
    UnorderedMap<u32, String> imported_lines;
    UnorderedSet<u32> global_lines, defined_lines;
    // Reflection must distinguish exported and non-exported declarations,
    // even when both occur on the same line. These are presumed token
    // positions before any diagnostic #line remapping.
    UnorderedMap<u32, Vec<Pair<u32, u32>>> unexported;
    void note_unexported(const Vec<Token>& tokens, usize first, usize end) {
        if (!opt.reflection) return;
        for (usize i = first; i < end;) {
            u32 line = tokens[i].line, lo = tokens[i].col, hi = lo;
            while (++i < end && tokens[i].line == line) {
                lo = min(lo, tokens[i].col);
                hi = max(hi, tokens[i].col);
            }
            unexported[line].push_back({lo, hi});
        }
    }
    String header_tokens, header_macros;
    // A header unit is keyed by its canonical source, never by its spelling
    // in the importer. Retain the same bytes across preprocessing and parsing.
    UnorderedMap<String, String> header_data;
    UnorderedMap<String, String> header_locations;
    UnorderedMap<u32, String> header_imports;
    Vec<String> scan_headers;
    u32 last_line = 0, first_owned = 0;
    static inline NativeModules* current = nullptr;
    static bool is_header(StringView name) { return name.starts_with("@/") || name.starts_with("@<"); }
    String header_id() const { return opt.builtin_unit ? "<" + String(opt.input) + ">" : canonical_path(opt.input); }
    static String scan_name(String file) {
        if (!file.starts_with('/') && !file.starts_with("./") && !file.starts_with('<')) file = "./" + file;
        return file;
    }

    void activate() {
        current = this;
        if (interface || partition) parse_setup.native_module_init = owner;
        // A non-partition implementation implicitly imports its primary.
        if (!owner.empty() && !interface && !partition) initializers.push_back(owner);
        for (const Edge& e : edges) add_initializer(initializers, e.name);
        if (!initializers.empty()) parse_setup.native_module_inits = &initializers;
        if (standard_line || !library_views.empty()) parse_setup.native_standard_only = [](SrcLoc at) {
            auto origin = current->imported_lines.find(at.line);
            if (origin != current->imported_lines.end()) {
                auto it = current->library_views.find(origin->second);
                return it != current->library_views.end() && it->second.local == 1;
            }
            return current->standard_line && at.line >= current->standard_line
                && (!current->compat_line || at.line < current->compat_line);
        };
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
            auto it = current->imported_lines.find(at.line);
            return it != current->imported_lines.end() && !is_header(it->second);
        };
        parse_setup.native_module_defined = [](SrcLoc at) { return current->defined_lines.contains(at.line); };
        if (!unexported.empty()) parse_setup.native_module_unexported = [](SrcLoc at) {
            auto it = current->unexported.find(at.line);
            if (it != current->unexported.end())
                for (auto [lo, hi] : it->second)
                    if (lo <= at.col && at.col <= hi) return true;
            return false;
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
        parse_setup.native_module_init = {};
        parse_setup.native_module_inits = nullptr;
        parse_setup.native_standard_only = nullptr;
        parse_setup.native_module_at = nullptr;
        parse_setup.native_module_imported = nullptr;
        parse_setup.native_module_defined = nullptr;
        parse_setup.native_module_unexported = nullptr;
        parse_setup.native_module_dependency = nullptr;
        parse_setup.native_module_visible = nullptr;
    }

    // File-based GCC mapper protocol. Do not spawn a mapper program or
    // interpret a socket / descriptor specification as a local filename.
    static void read_mapper(Options& opt, Vec<String>& deps) {
        String file = opt.module_mapper, ident, root;
        if (usize pos = file.find('?'); pos != String::npos) {
            ident = file.substr(pos+1);
            file.resize(pos);
            if (ident.empty()) fatal("empty module mapper identifier");
        }
        if (file.empty() || file.find_first_of("|=<>") == 0 || file.contains(':'))
            fatal("only file-based module mappers are supported");
        String raw;
        if (!read_regular_file(file.c_str(), raw)) fatal("cannot read module mapper '{}'", file);
        deps.push_back(file);
        auto trim = [](StringView s) {
            usize begin = s.find_first_not_of(" \t\r");
            if (begin == StringView::npos) return StringView{};
            return s.substr(begin, s.find_last_not_of(" \t\r") - begin + 1);
        };
        bool first = true;
        for (usize off = 0; off < raw.size();) {
            usize end = raw.find('\n', off);
            if (end == String::npos) end = raw.size();
            StringView line = trim(StringView(raw).substr(off, end-off));
            off = end+1;
            if (line.empty()) continue;
            auto word = [&]() {
                usize sep = line.find_first_of(" \t");
                String key(line.substr(0, sep));
                line = sep == StringView::npos ? StringView{} : trim(line.substr(sep));
                return key;
            };
            if (!ident.empty() && word() != ident) continue;
            String key = word();
            if (line.empty() || line.contains('\0') || key.contains('\0') || key.empty())
                fatal("invalid module mapper entry in '{}'", file);
            if (key == "$root") {
                if (!first) fatal("module mapper $root must be the first active entry");
                root = line;
            } else {
                String path(line);
                if (!root.empty() && root != "." && !path.starts_with('/')) path = root + "/" + path;
                if (!opt.module_paths.emplace(key, path).second)
                    fatal("duplicate module mapper entry '{}'", key);
            }
            first = false;
        }
    }

    String path(const String& name, StringView hint = {}, bool producing = false) const {
        if (auto it = opt.module_paths.find(name); it != opt.module_paths.end()) return it->second;
        if (!producing && !opt.prebuilt_dirs.empty()) {
            String stem = name;
            std::replace(stem.begin(), stem.end(), ':', '-');
            for (const String& dir : opt.prebuilt_dirs) {
                String file = dir + "/" + stem + ".pcm";
                if (file_exists(file)) return file;
            }
        }
        if (!hint.empty()) return String(hint);
        if (!opt.module_mapper.empty()) fatal("module mapper has no entry for '{}'", name);
        return opt.module_dir + "/" + name + ".fmi";
    }
    String format() const {
        return "ftlc-interface 2 " + target_name() + " " + std::to_string(lib_source_hash)
             + (opt.strict_std ? " strict" : "") + (opt.cxx26 ? " 26 " : " 23 ")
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

    String header_path(const String& file, StringView hint = {}) const {
        if (auto it = opt.module_paths.find(file); it != opt.module_paths.end()) return it->second;
        if (file.starts_with("<") && file.ends_with(">")) {
            String name = file.substr(1, file.size()-2);
            if (auto it = opt.module_paths.find(name); it != opt.module_paths.end()) return it->second;
        }
        // Indirect edges retain the canonical identity rather than the
        // original quote/angle spelling. Resolve explicit relative maps too.
        for (const auto& [key, path] : opt.module_paths) {
            if (file_exists(key) && canonical_path(key) == file) return path;
            for (const auto& dir : opt.include_dirs) {
                String candidate = dir + "/" + key;
                if (file_exists(candidate) && canonical_path(candidate) == file) return path;
            }
        }
        if (!hint.empty()) return String(hint);
        return opt.module_dir + "/header-" + std::to_string(fnv1a(file)) + ".fmi";
    }
    String output_path() const {
        if (!opt.module_output.empty()) return opt.module_output;
        return opt.header_unit ? header_path(header_id()) : path(owner, {}, true);
    }
    void check_paths() const {
        if (opt.syntax_only && !opt.header_unit && !opt.module_only) return;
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
        String file = !opt.pcm_input && (interface || partition || opt.header_unit) ? output_path() : String{};
        if (same(file, opt.output) || same(file, opt.input) || same(file, opt.dep_file))
            fatal("module interface output '{}' conflicts with another input or output", file);
        for (const String& dep : deps)
            if (same(file, dep) || same(opt.output, dep) || same(opt.dep_file, dep))
                fatal("output conflicts with dependency '{}'", dep);
    }
    void publish() const {
        if (opt.pcm_input || (!interface && !partition && !opt.header_unit)) return;
        String data = format();
        if (opt.header_unit) {
            put_field(data, "header", header_id());
            put_field(data, "tokens", header_tokens);
            put_field(data, "macros", header_macros);
        } else {
            put_field(data, "name", owner);
            put_field(data, "kind", private_fragment ? "private" : interface ? "interface" : "partition");
            if (!precompiled_tokens.empty()) put_field(data, "unit", precompiled_tokens);
        }
        if (!omp.empty()) put_field(data, "omp", omp);
        if (library.local) put_field(data, "library", std::to_string(library.local*10 + library.visible));
        for (const Edge& edge : edges) {
            if (!edge.before.empty()) put_field(data, "before", edge.before);
            // CMake supplies only direct import paths to each compile.
            // A later map always overrides this transitive location.
            if (!opt.module_mapper.empty()) {
                String file = is_header(edge.name) ? header_locations.at(edge.name) : path(edge.name);
                put_field(data, "location", canonical_path(file));
            }
            put_field(data, edge.exported ? "export" : "import", edge.name + " " + edge.fingerprint);
        }
        for (const Fragment& part : fragments) {
            const char* field = part.global ? "global" : part.local ? "local"
                : part.definition ? (part.visible ? "api-fn" : "internal-fn") : part.visible ? "api" : "internal";
            put_field(data, field, part.text);
        }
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
    // Verify all bytes before using any stored path, macro or token stream.
    StringView payload(StringView data, auto bad) const {
        String prefix = format();
        usize end = data.rfind("\nend ");
        if (!data.starts_with(prefix) || end == StringView::npos || end+1 < prefix.size()) bad();
        StringView tail = data.substr(++end);
        if (field_text(tail, "end", bad) != std::to_string(fnv1a(data.substr(0, end))) || !tail.empty()) bad();
        return data.substr(prefix.size(), end-prefix.size());
    }
    void index_file(Options& options, const String& file) {
        auto bad = [&] { fatal("invalid or incompatible module interface '{}'", file); };
        String data = read_file(file.c_str());
        StringView in = payload(data, bad);
        bool header = in.starts_with("header ");
        String name(field_text(in, header ? "header" : "name", bad));
        if (!header && !valid(name)) bad();
        if (!options.module_paths.emplace(name, file).second)
            fatal("duplicate module file for '{}'", name);
        if (!contains(deps, file)) deps.push_back(file);
    }
    // OpenMP lowering introduces unspellable identifiers (notably named
    // locks). Restore their token identity only within the owning BMI.
    using OmpNames = UnorderedMap<u32, u32>;
    static String omp_alias(usize i) { return "__ftl_bmi_omp_" + std::to_string(i); }
    static void restore_omp(Token& t, const OmpNames& names) {
        if (t.kind == Tok::Ident && !names.empty())
            if (auto it = names.find(t.sym); it != names.end()) t.sym = it->second, t.spelling = 0;
    }
    template<class Bad> static void read_omp(StringView data, LexResult& lx, OmpNames& names, Bad bad) {
        if (data.empty() || (data[0] != '1' && data[0] != '2')) bad();
        lx.module_omp = max(lx.module_omp, u8(data[0]-'0'));
        data.remove_prefix(1);
        while (!data.empty()) {
            if (data.front() != ' ') bad();
            data.remove_prefix(1);
            StringView name = data.substr(0, data.find(' '));
            bool lock = name.starts_with(".gomp_critical_user_");
            if ((!lock && !name.starts_with("__ftl.omp.")) || name.contains('\0')) bad();
            u32 sym = interner().intern(String(name));
            names.emplace(interner().intern(omp_alias(names.size())), sym);
            if (lock && !contains(lx.module_locks, sym)) lx.module_locks.push_back(sym);
            data.remove_prefix(name.size());
        }
    }
    void restore_unit(LexResult& lx, usize base) {
        auto bad = [&] { fatal("invalid or incompatible precompiled module '{}'", opt.input); };
        String data = read_file(opt.input);
        StringView in = payload(data, bad);
        auto field = [&](StringView key) { return field_text(in, key, bad); };
        expected_module = field("name");
        StringView kind = field("kind");
        if (!valid(expected_module) || (kind != "interface" && kind != "partition" && kind != "private")) bad();
        StringView unit = field("unit");
        OmpNames markers;
        if (in.starts_with("omp ")) read_omp(field("omp"), lx, markers, bad);
        if (in.starts_with("library ")) field("library");
        while (in.starts_with("import ") || in.starts_with("export ") || in.starts_with("location ")) {
            if (in.starts_with("location ")) field("location");
            bool visible = in.starts_with("export ");
            StringView edge = field(visible ? "export" : "import");
            usize sep = edge.rfind(' ');
            if (sep == StringView::npos) bad();
            expected_edges.push_back({String(edge.substr(0, sep)), String(edge.substr(sep+1)), visible, {}});
        }
        // These tokens have already been preprocessed. Re-lex without
        // re-expanding macros or opening the original source and headers.
        Token eof = lx.tokens.back();
        lx.tokens.resize(base);
        lex_source(unit.data(), unit.data()+unit.size(), {1, 1}, lx, lx.tokens);
        for (usize i = base; i < lx.tokens.size(); ++i) restore_omp(lx.tokens[i], markers);
        lx.tokens.push_back(eof);
        lx.pasted_name = true;
    }
    String import_header(StringView name, bool angle, StringView source, SrcLoc at) {
        if (source.empty()) source = opt.input;
        IncludeFiles search{opt.include_dirs, opt.quote_count};
        String resolved = search.resolve_include(name, angle, String(source.substr(0, source.rfind('/') + 1)));
        if (resolved.empty() && !builtin_header(name, true)) fatal(at, "cannot find header unit '{}'", name);
        String id = resolved.empty() ? "<" + String(name) + ">" : canonical_path(resolved);
        if (header_imports.contains(at.line)) fatal(at, "multiple header imports on a single line");
        String key = "@" + id;
        header_imports[at.line] = key;
        if (header_data.contains(key)) return {};
        if (opt.preprocess) scan_headers.push_back(scan_name(resolved.empty() ? id : resolved));
        String file = header_path(id);
        if (auto it = opt.module_paths.find(String(name)); it != opt.module_paths.end()) file = it->second;
        if (!file_exists(file)) fatal(at, "header unit '{}' requires a compiled interface '{}'", name, file);
        if (!contains(deps, file)) deps.push_back(file);
        String data = read_file(file.c_str());
        auto bad = [&] { fatal(at, "invalid or incompatible header unit '{}' for '{}'", file, name); };
        StringView in = payload(data, bad);
        if (field_text(in, "header", bad) != id) bad();
        field_text(in, "tokens", bad);
        String defs(field_text(in, "macros", bad));
        if (in.starts_with("omp ")) field_text(in, "omp", bad);
        if (in.starts_with("library ")) field_text(in, "library", bad);
        while (in.starts_with("export ") || in.starts_with("before ") || in.starts_with("location ")) {
            if (in.starts_with("before ")) field_text(in, "before", bad);
            if (in.starts_with("location ")) field_text(in, "location", bad);
            field_text(in, "export", bad);
        }
        if (!in.empty()) bad();
        header_data.emplace(key, std::move(data));
        header_locations.emplace(key, file);
        return defs;
    }

    // Header units have no object file or _ZGI symbol. Their named imports
    // still participate in dynamic initialization, in declaration order.
    void add_initializer(Vec<String>& dst, const String& dep) {
        if (!is_header(dep)) {
            if (!contains(dst, dep)) dst.push_back(dep);
        } else if (auto it = header_initializers.find(dep); it != header_initializers.end()) {
            for (const String& name : it->second)
                if (!contains(dst, name)) dst.push_back(name);
        }
    }

    // All dependencies participate in invalidation. A private import is
    // reachable from the exporting template, never by an ordinary lookup
    // in the importing source.
    String load(const String& name, LexResult& lx, Vec<Token>& out, bool expose,
                bool reexport, SrcLoc at, StringView hint = {}) {
        bool hu = is_header(name);
        if ((hu ? name.find('\0') != String::npos || (opt.header_unit && name.substr(1) == header_id())
                : !valid(name)) || (name == owner && (interface || partition)))
            fatal(at, "invalid or cyclic module import '{}'", name);
        if (reexport && implementation_parts.contains(name))
            fatal(at, "cannot re-export an implementation partition");
        if (auto it = loaded.find(name); it != loaded.end()) return it->second;
        if (!expose)
            if (auto it = validated.find(name); it != validated.end()) return it->second;
        if (active.size() >= 128 || !active.insert(name).second)
            fatal(at, "cyclic or too deep module dependency on '{}'", name);
        String file = hu ? header_path(name.substr(1), hint) : path(name, hint);
        String bytes;
        auto cached = header_data.find(name);
        if (cached == header_data.end()) {
            if (!file_exists(file)) fatal(at, "module '{}' requires a compiled interface '{}'", name, file);
            if (!contains(deps, file)) deps.push_back(file);
            bytes = read_file(file.c_str());
        }
        const String& data = cached == header_data.end() ? bytes : cached->second;
        auto bad = [&] { fatal(at, "invalid or incompatible module interface '{}' for '{}'", file, name); };
        StringView in = payload(data, bad);
        auto field = [&](StringView key) { return field_text(in, key, bad); };
        StringView header_part;
        if (hu) {
            if (field("header") != StringView(name).substr(1)) bad();
            header_part = field("tokens");
            field("macros");
        } else {
            if (field("name") != name) bad();
            StringView kind = field("kind");
            if (kind != "interface" && kind != "partition" && kind != "private") bad();
            if (kind == "private" && same_primary(owner, name))
                fatal(at, "a module with a private module fragment cannot have another module unit");
            if (kind == "partition") implementation_parts.insert(name);
            if (kind == "partition" && reexport) fatal(at, "cannot re-export an implementation partition");
            if (in.starts_with("unit ")) field("unit");
        }
        OmpNames markers;
        if (in.starts_with("omp ")) read_omp(field("omp"), lx, markers, bad);
        if (in.starts_with("library ")) {
            StringView view = field("library");
            if (view.size() != 2 || view[0] < '1' || view[0] > '2' || view[1] < '0' || view[1] > view[0]) bad();
            library_views[name] = {unsigned(view[0]-'0'), unsigned(view[1]-'0')};
        }
        bool fresh = !validated.contains(name);
        bool same_module = !hu && same_primary(owner, name);
        // Keep declaration order, including unexported declarations used
        // in template definitions. Only an implementation sees them directly.
        String local = "#" + name;
        if (fresh && !same_module) imports[name].push_back(private_scope(local));
        String gmf = "!" + name;
        auto restore = [&](StringView part, bool api, bool global, bool tu_local = false, bool definition = false) {
            if (opt.preprocess || !fresh || part.empty()) return;
            if (global || tu_local) imports[name].push_back(private_scope(gmf));
            usize before = out.size();
            lex_source(part.data(), part.data()+part.size(), {last_line+1, 1}, lx, out);
            if (!api && !hu && !global && !tu_local) note_unexported(out, before, out.size());
            for (usize i = before; i < out.size(); ++i) {
                restore_omp(out[i], markers);
                last_line = max(last_line, out[i].line);
                imported_lines.try_emplace(out[i].line, name);
                if (definition) defined_lines.insert(out[i].line);
                if (global || hu) global_lines.insert(out[i].line);
            }
            lx.pasted_name = true;
            if (before != out.size() && (global || tu_local || (api ? !expose : !same_module)))
                sections.push_back({global || tu_local ? gmf : api ? name : local, before, out.size()});
        };
        while (in.starts_with("import ") || in.starts_with("export ") || in.starts_with("location ")
               || (hu && in.starts_with("before "))) {
            if (hu && in.starts_with("before ")) restore(field("before"), true, false);
            StringView location;
            if (in.starts_with("location ")) {
                location = field("location");
                if (!location.starts_with('/') || location.contains('\0')) bad();
            }
            bool visible = in.starts_with("export ");
            if (hu && !visible) bad();
            StringView edge = field(visible ? "export" : "import");
            usize sep = edge.rfind(' ');
            if (sep == StringView::npos) bad();
            String dep(edge.substr(0, sep));
            // Units of the same module see non-exported imports too.
            if (load(dep, lx, out, expose && (visible || same_module), visible, at, location) != edge.substr(sep + 1))
                fatal(at, "stale module '{}': rebuild after changing '{}'", name, dep);
            if (fresh) {
                if (hu) add_initializer(header_initializers[name], dep);
                auto add = [&](Vec<u32>& dst) {
                    dst.push_back(private_scope(dep));
                    if (auto it = exports.find(dep); it != exports.end())
                        for (u32 s : it->second) if (!contains(dst, s)) dst.push_back(s);
                };
                add(imports[name]);
                // An import within a module also imports the unit's private
                // dependencies. Keep them reachable in that unit's templates,
                // without re-exporting them to ordinary clients.
                if (same_primary(name, dep)) {
                    u32 gmf = private_scope("!" + dep);
                    for (u32 scope : imports[dep])
                        if (scope != gmf && !contains(imports[name], scope)) imports[name].push_back(scope);
                }
                if (visible) add(exports[name]);
            }
        }
        String digest = std::to_string(fnv1a(data));
        auto prior = validated.emplace(name, digest).first;
        if (!fresh && prior->second != digest) fatal(at, "module '{}' changed during compilation", name);
        if (expose) loaded.emplace(name, digest);
        if (hu) restore(header_part, true, false);
        else while (in.starts_with("api ") || in.starts_with("internal ") || in.starts_with("global ") || in.starts_with("local ")
               || in.starts_with("api-fn ") || in.starts_with("internal-fn ")) {
            bool api = in.starts_with("api ") || in.starts_with("api-fn ");
            bool global = in.starts_with("global ");
            bool tu_local = in.starts_with("local ");
            bool definition = in.starts_with("api-fn ") || in.starts_with("internal-fn ");
            StringView part = field(global ? "global" : tu_local ? "local"
                : definition ? (api ? "api-fn" : "internal-fn") : api ? "api" : "internal");
            restore(part, api, global, tu_local, definition);
        }
        if (!in.empty()) bad();
        active.erase(name);
        return digest;
    }

    void process(LexResult& lx, usize base) {
        if (opt.pcm_input) restore_unit(lx, base);
        // Store only this unit's requirements. Imports are traversed on
        // their own and may contribute the same named critical sections.
        if (lx.module_omp) omp = std::to_string(lx.module_omp);
        OmpNames markers;
        for (const String& h : lx.includes)
            if (h.ends_with(".h") || (h.starts_with("c") && builtin_header(h.substr(1) + ".h", true))) {
                import_library(2, opt.header_unit, 1);
                break;
            }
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
                if (!omp.empty() && ts[a].kind == Tok::Ident) {
                    StringView name = interner().name(ts[a].sym);
                    if (name.starts_with("__ftl.omp.") || name.starts_with(".gomp_critical_user_")) {
                        auto [it, fresh] = markers.emplace(ts[a].sym, u32(markers.size()));
                        if (fresh) omp += " " + String(name);
                        s += omp_alias(it->second) + " ";
                        continue;
                    }
                }
                s += spell_token(lx, ts[a]);
                s += ' ';
            }
        };
        if ((opt.precompile || opt.pcm_output || opt.module_output.ends_with(".pcm")) && !opt.header_unit)
            for (usize k = base; tok(k) != Tok::Eof; ++k) {
                if (k != base && ts[k-1].line != ts[k].line) precompiled_tokens += '\n';
                append(precompiled_tokens, k, k+1);
            }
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
        usize header_cursor = base;
        String prefix, suffix;
        auto declarations = [&](auto&& self, usize i, usize end, bool exported, bool top) -> void {
            while (i < end && tok(i) != Tok::Eof) {
                usize start = i;
                bool exp = word(i) == "export";
                if (exp) ++i;
                bool decl = word(i) == "module";
                if (top && (decl || word(i) == "import") && tok(i+1) != Tok::LParen) {
                    SrcLoc loc = ts[start].loc();
                    if (opt.header_unit && decl) fatal(loc, "module declaration in a header unit");
                    ++i;
                    if (decl && tok(i) == Tok::Semi) {
                        if (exp || fragment || !owner.empty() || seen_decl) fatal(loc, "misplaced global module fragment");
                        fragment = true;
                        ++i;
                        continue;
                    }
                    if (decl && tok(i) == Tok::Colon && word(i+1) == "private" && tok(i+2) == Tok::Semi) {
                        if (exp || !interface || partition || private_fragment) fatal(loc, "invalid private module fragment");
                        for (const Edge& e : edges)
                            if (same_primary(e.name, owner)) fatal(loc, "private module fragment after a partition import");
                        private_fragment = true;
                        imports_done = false;
                        i += 3;
                        continue;
                    }
                    bool relative = !decl && tok(i) == Tok::Colon;
                    if (relative && owner.empty()) fatal(loc, "partition import outside a named module");
                    if (opt.pcm_input && !decl && tok(i) == Tok::Semi && edges.size() < expected_edges.size()
                        && is_header(expected_edges[edges.size()].name))
                        header_imports[loc.line] = expected_edges[edges.size()].name;
                    bool hu = !decl && tok(i) == Tok::Semi && header_imports.contains(loc.line);
                    String name = hu ? header_imports.at(loc.line) : relative ? owner.substr(0, owner.find(':')) : dotted(i);
                    if (tok(i) == Tok::Colon) {
                        if (!decl && !relative) fatal(loc, "use :partition for a partition import");
                        ++i;
                        name += ":" + dotted(i);
                    }
                    usize attributes = i;
                    while (tok(i) == Tok::LBrack && tok(i+1) == Tok::LBrack) i = close(i);
                    if ((!hu && !valid(name)) || tok(i) != Tok::Semi) fatal(loc, "unsupported named module directive");
                    ++i;
                    if (decl) {
                        if (!owner.empty() || (!fragment && (seen_decl || !edges.empty()))) fatal(loc, "misplaced module declaration");
                        owner = name;
                        interface = exp;
                        partition = name.find(':') != String::npos;
                        first_owned = ts[i-1].line;
                        // Includes can use logical lines beyond first_owned.
                        // Attachment follows token order, not file numbering.
                        if (fragment)
                            for (usize k = base; k < start; ++k)
                                if (ts[k].line > first_owned) global_lines.insert(ts[k].line);
                        if (!exp && !partition) {
                            load(name, lx, out, true, false, loc);
                            if (auto it = library_views.find(name); it != library_views.end())
                                import_library(it->second.local, false, loc.line);
                        }
                    } else {
                        if (exp && !opt.header_unit && (!interface || private_fragment)) fatal(loc, "export import outside an interface");
                        if (relative && private_fragment) fatal(loc, "partition import in a private module fragment");
                        if (name == owner) fatal(loc, "a module unit cannot import itself");
                        if (imports_done && !owner.empty()) fatal(loc, "import follows a module declaration sequence");
                        bool reexport = exp || opt.header_unit;
                        if (name == "std" || name == "std.compat") {
                            import_library(name == "std" ? 1 : 2, reexport, loc.line);
                            out.insert(out.end(), ts.begin()+start+usize(exp), ts.begin()+attributes);
                            out.push_back(ts[i-1]);
                        } else {
                            // Imports in a header unit are implicitly exported.
                            // Serialize the edge, never a copy of dependency tokens.
                            String hash = load(name, lx, out, true, reexport, loc);
                            if (auto it = library_views.find(name); it != library_views.end())
                                import_library(it->second.visible, reexport, loc.line);
                            if (opt.pcm_input && (edges.size() >= expected_edges.size()
                                || expected_edges[edges.size()].name != name
                                || expected_edges[edges.size()].fingerprint != hash
                                || expected_edges[edges.size()].exported != reexport))
                                fatal(loc, "stale precompiled module '{}': rebuild after changing '{}'", expected_module, name);
                            edges.push_back({name, hash, reexport, {}});
                            if (opt.header_unit) {
                                append(edges.back().before, header_cursor, start);
                                header_cursor = i;
                            }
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
                bool qualified = false, tu_local = false;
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
                    if (k == Tok::KwStatic) tu_local = true;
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
                if (opt.header_unit && body && !keep && !tu_local)
                    fatal(ts[begin].loc(), "non-inline function definition in a header unit is unsupported");
                out.insert(out.end(), ts.begin()+begin, ts.begin()+i);
                if (!owner.empty() && !visible && !tu_local) note_unexported(ts, begin, i);
                if (!record || word(begin) == "static_assert") continue;
                // Deduction and constant evaluation can still need declarations
                // of TU-local helpers, even in another unit of the same module.
                if (tu_local && visible) fatal(ts[begin].loc(), "cannot export a static declaration");
                // Qualified definitions already have a declaration.
                if (body && !keep && qualified) continue;
                bool definition = body && !keep && !global && !tu_local;
                if (fragments.empty() || fragments.back().visible != visible || fragments.back().global != global
                    || fragments.back().local != tu_local || fragments.back().definition != definition)
                    fragments.push_back({visible, global, tu_local, definition, {}});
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
        if (opt.pcm_input && (owner != expected_module || (!interface && !partition) || edges.size() != expected_edges.size()))
            fatal("precompiled module declaration does not match its interface");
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
            append(header_tokens, header_cursor, ts.size() - usize(!ts.empty() && ts.back().kind == Tok::Eof));
            header_macros = macro_definitions(lx);
        } else if (!interface && !partition && !opt.module_output.empty())
            fatal("-fmodule-output requires a module interface or partition");
        check_paths();
        if (!ts.empty() && ts.back().kind == Tok::Eof) out.push_back(ts.back());
        lx.tokens.resize(base);
        if (lx.module_omp) {
            global_lines.insert(++last_line);
            // Preprocessing has finished, so this enables parser handling
            // of lowered bodies without changing the importer's macros.
            if (lx.module_omp == 2) lex_options.native_omp = true;
            module_omp_prelude(lx, {last_line, 1});
        }
        lx.tokens.insert(lx.tokens.end(), out.begin(), out.end());
    }
};
}
