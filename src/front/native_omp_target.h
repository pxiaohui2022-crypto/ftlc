// MIT License, see LICENSE
// FTLC's x86-64 native backend supplies a host entry point. libgomp
// chooses the initial device when there is no registered device image.
// The target task, dependency graph and ICVs are owned by the runtime.
static constexpr StringView omp_target_runtime = R"(
extern "C" void GOMP_target_ext(int,void*,unsigned long,void**,unsigned long*,unsigned short*,unsigned,void**,void**) noexcept;
extern "C" void GOMP_target_data_ext(int,unsigned long,void**,unsigned long*,unsigned short*) noexcept;
extern "C" void GOMP_target_end_data() noexcept;
extern "C" void GOMP_target_update_ext(int,unsigned long,void**,unsigned long*,unsigned short*,unsigned,void**) noexcept;
extern "C" void GOMP_target_enter_exit_data(int,unsigned long,void**,unsigned long*,unsigned short*,unsigned,void**) noexcept;
extern "C" void GOMP_teams_reg(void*,void*,unsigned,unsigned,unsigned) noexcept;
extern "C" bool GOMP_teams4(unsigned,unsigned,unsigned,bool) noexcept;
extern "C" int omp_get_num_teams() noexcept;
extern "C" int omp_get_team_num() noexcept;
struct __ftl_omp_iterator_storage {
    void* ptr;
    __ftl_omp_iterator_storage() : ptr(nullptr) {}
    explicit __ftl_omp_iterator_storage(unsigned long bytes) : ptr(__ftl_omp_red_alloc(8,bytes)) {}
    ~__ftl_omp_iterator_storage() { if (ptr) __ftl_omp_red_free(ptr); }
};
template<class F> static void __ftl_omp_worker_target(void* p) {
    void** a = static_cast<void**>(p);
    if constexpr (std::is_trivially_copyable_v<F>) (*static_cast<F*>(a[0]))();
    else {
        F* owned = *static_cast<F**>(a[0]);
        (*owned)();
        owned->~F();
        __ftl_omp_free(owned,1);
    }
}
template<class F> static void __ftl_omp_run_target(int dev, unsigned long n, void** data,
        unsigned long* sizes, unsigned short* kinds, unsigned flags, void** deps, unsigned limit, const F& f) {
    // The runtime copies a deferred task's firstprivate arguments before
    // returning. A pointer to an automatic closure alone would dangle.
    F* owned = nullptr;
    if constexpr (std::is_trivially_copyable_v<F>) {
        unsigned log = 0;
        while ((1UL << log) < alignof(F)) ++log;
        data[0] = (void*)&f;
        sizes[0] = sizeof(F);
        kinds[0] = (log << 8) | 12;
    } else {
        // GOMP_target_ext has no copy callback. Construct once at encounter
        // and hand the worker ownership through a firstprivate pointer.
        void* storage = __ftl_omp_aligned_alloc(alignof(F),sizeof(F),1);
        if (!storage) __builtin_trap();
        owned = new(storage) F(f);
        data[0] = &owned;
        sizes[0] = sizeof(owned);
        kinds[0] = (3 << 8) | 12;
    }
    void* args[] = {(void*)640, (void*)(unsigned long)limit, nullptr};
    GOMP_target_ext(dev, (void*)&__ftl_omp_worker_target<F>, n, data, sizes, kinds, flags, deps, args);
}
template<class F> static void __ftl_omp_run_teams(unsigned count, unsigned limit, F f) {
    GOMP_teams_reg((void*)&__ftl_omp_worker<F>, (void*)&f, count, limit, 0);
}
)";

template<class Emit> struct OmpTargetPlan {
    const Vec<Token>& in;
    Vec<Token>& out;
    usize& i;
    SrcLoc loc;
    u32 end;
    Emit& emit;
    enum Mode { None, Region, Data, Enter, Exit, Update };
    Mode mode = None;
    bool teams = false, distribute = false, nested = false, nowait = false;
    bool dist_schedule = false, ancestor = false, nogroup = false;
    Vec<Token> device, test, lo, hi, limit, chunk, defer;
    static constexpr unsigned Self = 32, ImplicitType = 64;
    bool self_default = false;
    struct Section {
        Vec<Token> low, length;
        bool element;
        Vec<Token> stride;
    };
    struct Mapping {
        Vec<Token> object;
        Vec<Section> dims;
        int kind;
        String mapper;
        int transfer=-1;
        unsigned modifiers=0;
        String locator;
        // A dereference maps its pointee. Its base pointer is firstprivate,
        // just as for p[0:1]. Parentheses never change that distinction.
        const Token* base_name(bool direct = false) const {
            usize a = 0, b = object.size();
            if (direct && !dims.empty()) return nullptr;
            while (a < b) {
                if (!direct && object[a].kind == Tok::Star) ++a;
                else if (object[a].kind == Tok::LParen && object[b-1].kind == Tok::RParen) ++a, --b;
                else break;
            }
            if (a == b || object[a].kind != Tok::Ident || (direct && a+1 != b)) return nullptr;
            if (a+1 == b || object[a+1].kind == Tok::LBrack || object[a+1].kind == Tok::Dot
                || object[a+1].kind == Tok::Arrow) return &object[a];
            return nullptr;
        }
    };
#include "front/native_omp_target_iterator.h"
    struct Mapper {
        String name, type;
        u32 formal;
        usize stop;
        Vec<Mapping> fields;
        Vec<IteratorMap> groups;
        bool whole=false;
    };
    bool grow_mapper=false;
    Vec<Mapper>* mappers=nullptr;
    OmpAllocatePlan<Emit>* allocators=nullptr;
    Vec<Mapping> maps;
    OmpDependPlan<Emit> deps{in,out,i,loc,end,emit};
    struct DeviceItem { Token var; bool pointer; Mapping selection; };
    Vec<DeviceItem> addresses;
    Vec<Token> first;
    u8 defaults = 0, categories = 0;

    Tok at(usize p) const { return p >= in.size() ? Tok::Eof : in[p].kind; }
    bool word(usize p, StringView s) const {
        if (at(p) == Tok::Ident) return interner().name(in[p].sym) == s;
        return at(p) >= Tok::KwInt && at(p) <= Tok::KwNoexcept && keyword_text(at(p)) == s;
    }
    bool accept(StringView s) {
        if (!word(i,s)) return false;
        ++i;
        return true;
    }
    void take(Tok t) {
        if (at(i) != t) fatal(loc, "invalid OpenMP target or teams clause");
        ++i;
    }
    void copy(const Vec<Token>& tokens) {
        out.insert(out.end(), tokens.begin(), tokens.end());
    }
    Vec<Token> expression(Tok stop, Tok other = Tok::Eof, bool empty = false) {
        usize a = i;
        int depth = 0, conditional = 0;
        while (depth || (at(i) != stop && at(i) != other) || (conditional && at(i) == Tok::Colon)) {
            Tok k = at(i);
            if (k == Tok::Eof || (k == Tok::Ident && in[i].sym == end) || k == Tok::Semi || k == Tok::LBrace)
                fatal(loc, "unterminated OpenMP target expression");
            if (!depth && k == Tok::Question) ++conditional;
            if (!depth && k == Tok::Colon && conditional) --conditional;
            depth += (k == Tok::LParen || k == Tok::LBrack) - (k == Tok::RParen || k == Tok::RBrack);
            if (depth < 0) fatal(loc, "invalid OpenMP target expression");
            ++i;
        }
        if (!empty && a == i) fatal(loc, "empty OpenMP target expression");
        return Vec<Token>(in.begin()+a, in.begin()+i);
    }
    void parse(bool within_target) {
        if (accept("target")) {
            mode = Region;
            if (accept("data")) mode = Data;
            else if (accept("update")) mode = Update;
            else if (word(i,"enter") || word(i,"exit")) {
                mode = accept("enter") ? Enter : Exit;
                if (mode == Exit) ++i;
                if (!accept("data")) fatal(loc, "expected OpenMP target data directive");
            }
        }
        if (mode <= Region) {
            teams = accept("teams");
            distribute = accept("distribute");
        }
        nested = teams && (mode == Region || within_target);
    }
    void items(int kind, Vec<Mapping>& destination, String mapper={},int transfer=-1,unsigned modifiers=0) {
        for (;;) {
            Mapping m;
            m.kind = kind;
            m.mapper = mapper;
            m.transfer = transfer;
            m.modifiers = modifiers;
            usize start = i;
            // Keep general lvalues intact for normal expression parsing and
            // addressability checks. Only array sections need special syntax.
            while (at(i) != Tok::RParen && at(i) != Tok::Comma) {
                if (at(i) == Tok::LBrack && i > start) {
                    usize open = i++;
                    auto a = expression(Tok::Colon,Tok::RBrack,true);
                    if (at(i) == Tok::Colon) {
                        if (m.dims.empty()) m.object = Vec<Token>(in.begin()+start,in.begin()+open);
                        ++i;
                        auto n=expression(Tok::RBrack,Tok::Colon,true);
                        Vec<Token> step;
                        if (at(i)==Tok::Colon) {
                            ++i;
                            step=expression(Tok::RBrack,Tok::Eof,true);
                            if (!step.empty() && mode!=Update)
                                fatal(loc,"OpenMP array section stride requires target update");
                        }
                        m.dims.push_back({std::move(a),std::move(n),false,std::move(step)});
                    } else if (mode==Update && split_double_colon(m,a,start,open)) {
                        // The lexer can combine omitted-length colons.
                    } else {
                        if (a.empty()) fatal(loc, "empty OpenMP map subscript");
                        if (!m.dims.empty()) m.dims.push_back({std::move(a), {}, true});
                    }
                    take(Tok::RBrack);
                } else if (!m.dims.empty() || at(i) == Tok::Eof || at(i) == Tok::Semi || at(i) == Tok::RBrack
                    || at(i) == Tok::LBrace || at(i) == Tok::RBrace || (at(i) == Tok::Ident && in[i].sym == end)) {
                    fatal(loc, "invalid OpenMP target list item");
                } else if (at(i) == Tok::LParen) {
                    ++i;
                    expression(Tok::RParen, Tok::Eof, true);
                    take(Tok::RParen);
                } else ++i;
            }
            if (start == i) fatal(loc, "expected OpenMP map list item");
            if (m.dims.empty()) m.object = Vec<Token>(in.begin()+start,in.begin()+i);
            destination.push_back(std::move(m));
            if (at(i) != Tok::Comma) break;
            ++i;
        }
        take(Tok::RParen);
    }
    void defaultmap() {
        take(Tok::LParen);
        // Two bits per category on the synthetic worker marker. Mapping
        // attributes refer to shared storage on the initial device.
        self_default |= word(i,"self");
        int behavior = accept("default") ? 0 : accept("firstprivate") ? 2 : accept("none") ? 3
            : accept("to") || accept("from") || accept("tofrom") || accept("alloc") || accept("present")
              || accept("storage") || accept("self") ? 1 : -1;
        if (behavior < 0) fatal(loc, "invalid OpenMP defaultmap behavior");
        unsigned mask = 7;
        if (at(i) == Tok::Colon) {
            ++i;
            mask = accept("scalar") ? 1 : accept("aggregate") ? 2 : accept("pointer") ? 4 : accept("all") ? 7 : 0;
            if (!mask) fatal(loc, "invalid OpenMP defaultmap category");
        }
        take(Tok::RParen);
        if (categories & mask) fatal(loc, "repeated OpenMP defaultmap category");
        categories |= mask;
        for (unsigned k = 0; k < 3; ++k)
            if (mask & (1u << k)) defaults |= behavior << (2 * k);
    }
    void device_items(bool pointer) {
        ++i;
        take(Tok::LParen);
        Vec<Mapping> list;
        items(0, list);
        for (auto& m : list) {
            Token var = m.object[0];
            if (m.object.size()!=1 || var.kind != Tok::Ident || (pointer && !m.dims.empty()))
                fatal(var.loc(), "expected an OpenMP device variable");
            if (any_of(addresses, [&](const auto& a) { return a.var.sym == var.sym; }))
                fatal(var.loc(), "repeated OpenMP device variable");
            addresses.push_back({var,pointer,std::move(m)});
        }
    }
    bool clause(const OmpDirectiveNames& names) {
        using DN=OmpDirectiveNames;
        if (teams && lo.empty() && accept("num_teams")) {
            take(Tok::LParen);
            names.read(DN::Teams);
            lo = expression(Tok::RParen, Tok::Colon);
            if (at(i) == Tok::Colon) ++i, hi = expression(Tok::RParen);
            take(Tok::RParen);
        } else if ((teams || mode == Region) && limit.empty() && accept("thread_limit")) {
            take(Tok::LParen);
            names.read(teams ? DN::Teams : DN::Target);
            limit = expression(Tok::RParen);
            take(Tok::RParen);
        } else if (distribute && !dist_schedule && accept("dist_schedule")) {
            dist_schedule = true;
            take(Tok::LParen);
            names.read(DN::Distribute);
            if (!accept("static")) fatal(loc, "expected OpenMP dist_schedule(static)");
            if (at(i) == Tok::Comma) ++i, chunk = expression(Tok::RParen);
            take(Tok::RParen);
        } else if (!mode) return false;
        else if (mode == Region && accept("defaultmap")) defaultmap();
        else if (mode == Region && (word(i,"is_device_ptr") || word(i,"has_device_addr")))
            device_items(word(i,"is_device_ptr"));
        else if (mode == Data && (word(i,"use_device_ptr") || word(i,"use_device_addr")))
            device_items(word(i,"use_device_ptr"));
        else if (device.empty() && accept("device")) {
            take(Tok::LParen);
            if (mode==Region) names.read(DN::Target);
            if (at(i+1) == Tok::Colon && (word(i,"device_num") || word(i,"ancestor"))) {
                ancestor = word(i,"ancestor");
                i += 2;
            }
            device = expression(Tok::RParen);
            take(Tok::RParen);
        } else if (mode!=Region && word(i,"if")) {
            if (!test.empty()) fatal(loc, "repeated OpenMP target condition");
            ++i;
            take(Tok::LParen);
            bool compound = (mode==Data && accept("target_data")) || (mode==Enter && accept("target_enter_data"))
                || (mode==Exit && accept("target_exit_data")) || (mode==Update && accept("target_update"));
            bool specific = compound || accept("target");
            if (compound) take(Tok::Colon);
            else if (specific) {
                if (mode == Enter && !accept("enter")) fatal(loc,"expected target enter data");
                if (mode == Exit && !accept("exit")) fatal(loc,"expected target exit data");
                if (mode == Update && !accept("update")) fatal(loc,"expected target update");
                if ((mode == Data || mode == Enter || mode == Exit) && !accept("data")) fatal(loc,"expected target data");
                take(Tok::Colon);
            }
            test = expression(Tok::RParen);
            take(Tok::RParen);
        } else if (mode == Data && !nogroup && accept("nogroup")) {
            nogroup = true;
        } else if (!nowait && accept("nowait")) {
            nowait = true;
            if (at(i)==Tok::LParen) {
                ++i;
                if (mode==Region) names.read(DN::Target);
                defer=expression(Tok::RParen);
                take(Tok::RParen);
            }
        } else if (accept("depend")) deps.parse();
        else if (mode == Update && (word(i,"to") || word(i,"from"))) {
            int t = accept("to") ? 1 : 2;
            if (t == 2) ++i;
            take(Tok::LParen);
            String mapper;
            Vec<MapIterator> dimensions;
            if (((word(i,"mapper") || word(i,"iterator")) && at(i+1)==Tok::LParen)
                || (word(i,"present") && (at(i+1)==Tok::Colon || at(i+1)==Tok::Comma))) {
                for (;;) {
                    if (accept("present") && t<4) t|=148;
                    else if (word(i,"mapper") && mapper.empty()) mapper=mapper_name();
                    else if (word(i,"iterator") && dimensions.empty()) dimensions=map_iterators();
                    else fatal(loc,"invalid OpenMP motion modifier");
                    if (at(i)!=Tok::Comma) break;
                    ++i;
                }
                take(Tok::Colon);
            }
            map_items(t,std::move(dimensions),mapper);
        } else if (mode != Update && accept("map")) {
            take(Tok::LParen);
            unsigned modifier = 0;
            String mapper;
            usize start = i;
            Vec<MapIterator> dimensions;
            constexpr unsigned Named=128;
            while (word(i,"always") || word(i,"present") || word(i,"close") || word(i,"self")
                   || ((names.present&DN::Target) && word(i,"target"))
                   || ((word(i,"mapper") || word(i,"iterator")) && at(i+1)==Tok::LParen)) {
                unsigned bit = word(i,"always") ? 1 : word(i,"present") ? 2 : word(i,"mapper") ? 8
                               : word(i,"iterator") ? 16 : word(i,"self") ? Self : word(i,"target") ? Named : 4;
                if (modifier & bit) fatal(loc, "repeated OpenMP map modifier");
                modifier |= bit;
                if (bit==8) mapper=mapper_name();
                else if (bit==16) dimensions=map_iterators();
                else ++i;
                if (at(i)==Tok::Comma && at(++i)==Tok::Colon)
                    fatal(loc,"missing OpenMP map modifier");
            }
            // map(always,x) names two variables. map(always:x) modifies the
            // default mapping type, as does map(always,tofrom:x).
            bool implicit = modifier && at(i)==Tok::Colon;
            if (!implicit && at(i+1)!=Tok::Colon) {
                if (!mapper.empty() || !dimensions.empty()) fatal(loc,"OpenMP map modifier requires ':'");
                i = start, modifier = 0;
            }
            int t = mode == Enter ? 1 : mode == Exit ? 2 : 3;
            if (implicit) ++i;
            if (implicit || at(i+1)!=Tok::Colon) modifier|=ImplicitType;
            else {
                t = accept("to") ? 1 : accept("from") ? 2 : accept("tofrom") ? 3 : accept("alloc") ? 0
                    : accept("storage") ? (mode==Exit ? 23 : 0)
                    : accept("release") ? 23 : accept("delete") ? 7 : -1;
                take(Tok::Colon);
            }
            if (t < 0 || (mode == Enter && (t != 0 && t != 1)) || (mode == Exit && t != 2 && t != 23 && t != 7)
                || (mode != Exit && t > 3) || ((modifier&7) && t > 3))
                fatal(loc,"invalid OpenMP target map kind");
            // A present mapping without a forced transfer is FORCE_PRESENT.
            // ALWAYS_PRESENT_TO/FROM/TOFROM are separate libgomp kinds.
            modifier &= ~Named;
            map_items(map_kind(t,modifier),std::move(dimensions),mapper,t,modifier);
        } else return false;
        return true;
    }
    void value(const Vec<Token>& v, StringView otherwise) {
        if (!v.empty()) { emit("("); copy(v); emit(")"); }
        else emit(otherwise);
    }
    void address(const Mapping& m, const String& prefix = {}) {
        emit(lex_options.cxx ? "(void*)__ftl_omp_address(" : "(void*)&(");
        copy(m.object);
        for (usize d = 0; d < m.dims.size(); ++d) {
            emit("[");
            if (prefix.empty()) value(m.dims[d].low, "0");
            else emit(prefix + std::to_string(d));
            emit("]");
        }
        emit(")");
    }
    void mapping(const Mapping& m, String id, bool address_only = false, bool range_only = false) {
        const bool c = !lex_options.cxx;
        String off = "__ftl_lower" + id + "_", len = "__ftl_len" + id + "_";
        auto base = [&](usize d) {
            copy(m.object);
            for (usize j = 0; j < d; ++j) emit("[0]");
        };
        auto array = [&](usize d) {
            if (c) {
                emit("!__builtin_types_compatible_p(__typeof__(");
                base(d);
                emit("),__typeof__(&(");
                base(d+1);
                emit(")))");
            } else {
                emit("std::is_array_v<std::remove_reference_t<decltype(");
                base(d);
                emit(")>>");
            }
        };
        auto extent = [&](usize d) {
            emit("(sizeof(");
            base(d);
            emit(")/sizeof(");
            base(d+1);
            emit("))");
        };
        auto lower = [&](usize d, bool frozen) {
            if (frozen) emit(off + std::to_string(d));
            else value(m.dims[d].low, "0");
        };
        // With an omitted map type, p[:] is an assumed-size array if p
        // denotes a pointer. GOMP_MAP_ZERO_LEN_ARRAY_SECTION looks up its
        // containing mapping. A declared array still maps its full extent.
        // For members a mapper must also describe the pointer attachment.
        // Keep requiring an explicit bound there.
        bool assumed = !address_only && mode!=Update && m.dims.size()==1 &&
            m.object.size()==1 && m.object.front().kind==Tok::Ident &&
            !m.dims[0].element && m.dims[0].length.empty() &&
            ((m.modifiers&ImplicitType) || m.transfer==0 || m.transfer==23);
        if (assumed) {
            emit("const unsigned long "+len+"bytes=");
            array(0);
            emit(" ? sizeof(");
            base(0);
            emit(") : 0;");
        }
        auto length = [&](usize d, bool frozen) {
            const auto& s = m.dims[d];
            if (s.element) emit("1");
            else if (!s.length.empty()) value(s.length, "0");
            else {
                emit("(");
                if (assumed) {
                    array(d);
                    emit(" ? "+len+"bytes/sizeof(");
                    base(d+1);
                    emit(")");
                } else extent(d);
                emit(" - ");
                lower(d, frozen);
                if (assumed) emit(" : 0");
                emit(")");
            }
        };
        for (usize d = 0; d < m.dims.size(); ++d) {
            if (!assumed && !m.dims[d].element && m.dims[d].length.empty()) {
                emit(c ? "_Static_assert(" : "static_assert(");
                array(d);
                emit(", \"OpenMP target pointer section requires a length\");");
            }
            emit((c ? "__auto_type " : "const auto ") + off + std::to_string(d) + " = ");
            lower(d, false);
            emit("; const unsigned long " + len + std::to_string(d) + " = ");
            length(d, true);
            emit(";");
        }
        // After the first non-singleton dimension every trailing dimension
        // has to cover its entire row. A table of pointers is not a row.
        // Check constants at compile time. Evaluate dynamic bounds once.
        auto discontiguous = [&](bool frozen) {
            auto count = [&](usize d) {
                if (frozen) emit(len + std::to_string(d));
                else length(d, false);
            };
            emit("(");
            for (usize d = 0; d < m.dims.size(); ++d) {
                count(d);
                emit(" && ");
            }
            emit("(");
            for (usize d = 1; d < m.dims.size(); ++d) {
                if (d > 1) emit(" || ");
                emit("((");
                for (usize j = 0; j < d; ++j) {
                    if (j) emit(" || ");
                    count(j);
                    emit(" > 1");
                }
                emit(") && (");
                lower(d, frozen);
                emit(" || !(");
                array(d);
                emit(") || ");
                count(d);
                emit(" != ");
                extent(d);
                emit("))");
            }
            emit("))");
        };
        if (m.dims.size() > 1) {
            emit(c ? "_Static_assert(" : "static_assert(");
            emit("!__builtin_constant_p(");
            discontiguous(false);
            emit(") || !");
            discontiguous(false);
            emit(", \"OpenMP target array section is not contiguous\"); if (");
            discontiguous(true);
            emit(") __builtin_trap();");
        }
        emit("__ftl_map[" + id + "] = ");
        if (!m.locator.empty()) emit(m.locator + " = ");
        address(m, off);
        if (address_only) {
            if (mode == Data) {
                emit("; const unsigned long __ftl_bias" + id + " = (unsigned long)__ftl_map[" + id
                     + "] - (unsigned long)&");
                copy(m.object);
                emit("[0]");
            }
            return;
        }
        emit("; __ftl_sizes[" + id + "] = sizeof(");
        base(m.dims.size());
        emit(")");
        for (usize d = 0; d < m.dims.size(); ++d) emit(" * " + len + std::to_string(d));
        if (range_only) { emit(";"); return; }
        emit("; { unsigned __ftl_log = 0; while ((1UL << __ftl_log) < __alignof__(");
        base(m.dims.size());
        emit(")) ++__ftl_log; __ftl_kinds[" + id + "] = (__ftl_log << 8) | (");
        if (!m.dims.empty()) emit("!__ftl_sizes[" + id + "] ? 15 : ");
        emit(std::to_string(m.kind) + "); }");
    }
    void device_item(const DeviceItem& item, String id) {
        bool region = mode == Region;
        if (region && (any_of(maps,[&](const auto& m) { return m.base_name() && m.base_name()->sym == item.var.sym; })
            || any_of(first,[&](const auto& t) { return t.sym == item.var.sym; })))
            fatal(item.var.loc(), "conflicting OpenMP target device and data clauses");
        if (item.pointer) {
            if (lex_options.cxx) {
                String type = "__ftl_device_type" + id;
                emit("using " + type + " = std::remove_reference_t<decltype(");
                out.push_back(item.var);
                emit(")>; static_assert(std::is_pointer_v<" + type + ">");
                if (region) emit(" || std::is_array_v<" + type + ">");
            } else {
                emit("_Static_assert(__builtin_classify_type(");
                out.push_back(item.var);
                emit(")==5");
                if (!region) {
                    emit(" && __builtin_types_compatible_p(__typeof__(");
                    out.push_back(item.var);
                    emit("),__typeof__(1?");
                    out.push_back(item.var);
                    emit(":");
                    out.push_back(item.var);
                    emit("))");
                }
            }
            emit(", \"expected an OpenMP device pointer\");");
        }
        // FIRSTPRIVATE_INT passes an address verbatim to the target.
        // USE_DEVICE_PTR asks the data environment to translate it in place.
        if (!item.selection.dims.empty()) mapping(item.selection,id,true);
        else {
            emit("__ftl_map[" + id + "] = (void*)");
            if (!item.pointer) emit("&");
            out.push_back(item.var);
        }
        emit("; __ftl_sizes[" + id + "] = 0; __ftl_kinds[" + id + "] = " + (region ? "13;" : "14;"));
    }
    void bind_address(const DeviceItem& item, String id) {
        Token bind = item.var;
        bind.sym = interner().intern(item.pointer ? "__ftl.omp.use.ptr"
            : item.selection.dims.empty() ? "__ftl.omp.use.addr" : "__ftl.omp.use.section");
        out.push_back(bind);
        out.push_back(item.var);
        // The runtime translates the selected element. Restore the base
        // address so the source subscripts are still relative to element 0.
        emit(String(" = (unsigned long)")+(grow_mapper ? "__ftl_out_map[" : "__ftl_map[")+id+"]");
        if (!item.selection.dims.empty()) emit(" - __ftl_bias" + id);
        emit(";");
    }
#include "front/native_omp_mapper.h"
#include "front/native_omp_motion.h"

    template<class BeforeTeams> bool begin(const BeforeTeams& before_teams) {
        if (!mode && !teams) return false;
        const bool c = !lex_options.cxx;
        if (mode) {
            bool region = mode == Region;
            if (!region && maps.empty() && iterated.empty() && addresses.empty())
                fatal(loc, "missing OpenMP target data mapping");
            if (mode==Update) motion_sections();
            if (region) for (usize j=0; j<maps.size(); ++j) {
                auto& m = maps[j];
                // The runtime map may later expand a mapper into many
                // descriptors. Remember the original lvalue exactly once.
                if (m.dims.empty() && !m.base_name()) {
                    m.locator = "__ftl_omp_locator" + std::to_string(j);
                    emit("void* " + m.locator + ";");
                }
            }
            usize extra=0;
            for (const auto& m:maps) extra+=mapper_capacity(m);
            String count = std::to_string(maps.size()+addresses.size()+region+extra);
            if (ancestor) {
                // On the initial device the parent is the host. Do not
                // reinterpret the ancestor depth as a physical device ID.
                emit(c ? "_Static_assert(!__builtin_constant_p(" : "static_assert(!__builtin_constant_p(");
                value(device,"0");
                emit(") || ");
                value(device,"0");
                emit(" == 1, \"OpenMP ancestor depth must be one\"); if ((");
                value(device,"0");
                emit(" | 0) != 1) __builtin_trap(); int __ftl_device = -2;");
            } else {
                emit("int __ftl_device = ");
                if (!test.empty()) { value(test,"0"); emit(" ? "); }
                value(device,"-1");
                if (!test.empty()) emit(" : -2");
                emit(";");
                if (!device.empty()) emit("if (__ftl_device == -1) __ftl_device = -2;");
            }
            bool self=self_default;
            UnorderedMap<u32,bool> mapped;
            auto check=[&](const Mapping& m) {
                bool identity=(m.modifiers&Self)!=0;
                self |= identity;
                if (const Token* base=m.base_name()) {
                    auto [it,fresh]=mapped.emplace(base->sym,identity);
                    if (!fresh && it->second!=identity)
                        fatal(loc,"inconsistent OpenMP self maps for the same base");
                }
            };
            for (const auto& m:maps) check(m);
            for (const auto& group:iterated) for (const auto& m:group.items) check(m);
            // Initial-device maps already alias the original storage.
            // Never emulate a self map with a transfer to another device.
            if (self)
                emit("if (__ftl_device!=-2 && !__ftl_omp_initial_device("
                     "__ftl_device==-1 || __ftl_device==-5 ? omp_get_default_device() : __ftl_device)) __builtin_trap();");
            if (!defer.empty()) {
                emit("const unsigned __ftl_defer=");
                value(defer,"0");
                emit(" ? 1u : 0u;");
            }
            bool implicit = region && any_of(*mappers,[&](const Mapper& d) {
                return d.name=="default" && i<d.stop;
            });
            if (!iterated.empty()) {
                if (implicit) fatal(loc,"OpenMP iterator with an implicit mapper is not supported");
                allocate_iterator_maps(count);
            } else if (implicit) {
                emit("void** __ftl_map; unsigned long* __ftl_sizes; unsigned short* __ftl_kinds; void* __ftl_root;");
                omp_c_marker(out,loc,"__ftl.omp.mapper");
                emit("(__ftl_map,__ftl_sizes,__ftl_kinds,__ftl_root,"+count+")");
            } else emit("void* __ftl_map[" + count + "]; unsigned long __ftl_sizes[" + count
                      + "]; unsigned short __ftl_kinds[" + count + "];");
            usize k = region;
            for (const auto& m : maps) if (!mapper_capacity(m)) mapping(m, std::to_string(k++));
            usize addr_start=k;
            for (const auto& item : addresses) device_item(item, std::to_string(k++));
            if (extra || implicit) {
                grow_mapper=any_of(*mappers,[&](const Mapper& d) {
                    return !d.groups.empty() && i<d.stop && ((implicit && d.name=="default")
                        || any_of(maps,[&](const auto& m) {return visible(d,m);}));
                });
                if (grow_mapper) {
                    if (!iterated.empty()) fatal(loc,"nested OpenMP map iterators are not supported");
                    emit("unsigned long __ftl_map_capacity="+count+";");
                    emit(c ? "void* __ftl_map_owner=(void*)0;" :
                             "__ftl_omp_iterator_storage __ftl_buffer; void*& __ftl_map_owner=__ftl_buffer.ptr;");
                }
                emit("unsigned long __ftl_map_count="+std::to_string(k)+";"
                     "void** __ftl_out_map=__ftl_map; unsigned long* __ftl_out_size=__ftl_sizes;"
                     "unsigned short* __ftl_out_kind=__ftl_kinds;");
                for (const auto& m:maps) if (mapper_capacity(m)) map_object(m);
                count="__ftl_map_count";
            }
            if (!iterated.empty()) {
                expand_iterator_maps(count);
                count="__ftl_rows_used";
            }
            deps.prepare();
            String args = "(__ftl_device," + count + (grow_mapper
                ? ",__ftl_out_map,__ftl_out_size,__ftl_out_kind" : ",__ftl_map,__ftl_sizes,__ftl_kinds");
            String flags = "," + std::to_string((mode==Exit ? 2 : 0) + (nowait && defer.empty())) +
                           (defer.empty() ? "" : "|__ftl_defer") +
                           (deps.empty() ? ",(void**)0" : ",__ftl_deps");
            if (mode == Data) {
                // The three constituent tasks execute immediately. Even an
                // included task must respect predecessors and wait for the
                // taskgroup around the block unless nogroup was requested.
                if (!defer.empty()) emit("(void)__ftl_defer;");
                if (!deps.empty()) emit("GOMP_taskwait_depend(__ftl_deps);");
                emit("GOMP_target_data_ext" + args + ");");
                if (!nogroup) emit("GOMP_taskgroup_start();");
                k = addr_start;
                for (const auto& item : addresses) bind_address(item, std::to_string(k++));
            }
            else if (!region) {
                emit((mode == Update ? "GOMP_target_update_ext" : "GOMP_target_enter_exit_data") + args + flags + ");");
                deps.finish();
                free_iterator_maps();
                free_mapper_buffer();
                return true;
            } else {
                if (c) {
                    emit("void* __ftl_target_args[] = {(void*)640,(void*)(unsigned long)");
                    if (teams) emit("0");
                    else value(limit,"0");
                    emit(",(void*)0};");
                }
                if (implicit) {
                    omp_c_marker(out,loc,"__ftl.omp.mappings");
                    for (usize j=mappers->size();j;) {
                        const auto& d=(*mappers)[--j];
                        if (d.name!="default" || i>=d.stop) continue;
                        emit("("+d.type+","+std::to_string(3*d.fields.size()+1)+")");
                        map_record(d,Mapping{{},{},3});
                    }
                }
                if (c) {
                    omp_c_marker(out, loc, "__ftl.omp.c.target");
                    emit(args + flags + ",__ftl_target_args");
                } else {
                    emit("__ftl_omp_run_target" + args + flags + ",");
                    if (teams) emit("0");
                    else value(limit,"0");
                }
                emit(implicit ? ", [&,__ftl_omp_mapped_target_marker" : ", [&,__ftl_omp_target_marker");
                out.back().suffix = defaults;
                for (const auto& s:allocators->specs)
                    if (!s.local && !s.handle.empty()) emit(", "+s.handle);
                UnorderedSet<u32> seen;
                // An array stays shared. A pointer used as the base of
                // a section is firstprivate, so deferred work cannot refer
                // to an expired (or reassigned) pointer variable.
                for (const auto& m : maps) {
                    if (const Token* name = m.base_name(true)) {
                        if (seen.insert(name->sym).second) {
                            emit(", &");
                            out.push_back(*name);
                        }
                    } else if (!m.locator.empty()) {
                        // A call returning T& or conditional lvalue can name
                        // a scalar only known when the directive is met.
                        emit(",__ftl_omp_target_alias_marker " + m.locator);
                    }
                }
                for (const auto& item : addresses) {
                    emit(item.pointer || !item.selection.dims.empty() ? ",__ftl_omp_target_item_marker " : ", &");
                    out.push_back(item.var);
                }
                for (const auto& v : first) if (seen.insert(v.sym).second) {
                    // A synchronous allocated firstprivate constructs its copy
                    // in the requested storage, not in a temporary closure.
                    emit(!nowait && allocators->find(v.sym) ? ",&" : ",");
                    out.push_back(v);
                }
                if (defaults || implicit) for (const auto& m : maps) {
                    const Token* base = m.base_name();
                    if (base && seen.insert(base->sym).second) {
                        emit(",__ftl_omp_target_item_marker ");
                        out.push_back(*base);
                    }
                }
                if (defaults) for (const auto& group:iterated) for (const auto& m:group.items) {
                    const Token* base=m.base_name();
                    if (base && none_of(group.dims,[&](const auto& d){return d.var.sym==base->sym;})
                        && seen.insert(base->sym).second) {
                        emit(",__ftl_omp_target_item_marker ");
                        out.push_back(*base);
                    }
                }
                emit(c ? "] {" : "]() mutable {");
                allocators->open_target();
            }
        }
        if (teams) {
            before_teams();
            emit("const unsigned __ftl_teams = ");
            value(lo,"0");
            emit(", __ftl_limit = ");
            value(limit,"0");
            emit(";");
            if (nested) {
                emit("const unsigned __ftl_upper = ");
                value(hi,"__ftl_teams");
                emit(c ? "; _Bool __ftl_first = 1;" : "; bool __ftl_first = true;");
                emit("while (GOMP_teams4(__ftl_teams,__ftl_upper,__ftl_limit,__ftl_first)) {__ftl_first=0;");
            } else if (c) {
                omp_c_marker(out, loc, "__ftl.omp.c.teams");
                emit("(__ftl_teams,__ftl_limit,[&,__ftl_omp_parallel_marker] {");
            } else emit("__ftl_omp_run_teams(__ftl_teams,__ftl_limit,[&,__ftl_omp_parallel_marker]() {");
        }
        return false;
    }
    void partition() {
        if (!distribute) return;
        emit("const __ftl_omp_u64 __ftl_total = __ftl_n, __ftl_num = omp_get_num_teams(), __ftl_rank = omp_get_team_num();");
        if (chunk.empty()) {
            emit(R"(
const __ftl_omp_u64 __ftl_dt = __ftl_total/__ftl_num, __ftl_dr = __ftl_total%__ftl_num;
const __ftl_omp_u64 __ftl_dist = __ftl_rank*__ftl_dt + (__ftl_rank < __ftl_dr ? __ftl_rank : __ftl_dr);
{
const __ftl_omp_u64 __ftl_n = __ftl_dt + (__ftl_rank < __ftl_dr);
)");
        } else {
            emit("const __ftl_omp_u64 __ftl_dc = ");
            copy(chunk);
            emit(R"(;
if (!__ftl_dc) __builtin_trap();
const __ftl_omp_u64 __ftl_ds = __ftl_total / __ftl_dc + (__ftl_total % __ftl_dc != 0);
for (__ftl_omp_u64 __ftl_dk = __ftl_rank; __ftl_dk < __ftl_ds;
    __ftl_dk = __ftl_ds - __ftl_dk > __ftl_num ? __ftl_dk + __ftl_num : __ftl_ds) {
    const __ftl_omp_u64 __ftl_dist = __ftl_dk * __ftl_dc;
    const __ftl_omp_u64 __ftl_n = __ftl_total - __ftl_dist < __ftl_dc ? __ftl_total - __ftl_dist : __ftl_dc;
)");
        }
    }
    void close(bool team_scope,bool initial_group) {
        if (distribute) emit("}");
        if (team_scope) emit("});");
        if (initial_group)
            emit("GOMP_taskgroup_end(); __ftl_omp_group_root=__ftl_parent_group; __ftl_omp_group_free(&__ftl_group);");
        if (teams) emit(nested ? "}" : "});");
        if (mode == Region) {
            allocators->close_target();
            emit("});");
        }
        if (mode == Data) {
            if (!nogroup) emit("GOMP_taskgroup_end();");
            emit("GOMP_target_end_data();");
        }
        deps.finish();
        free_iterator_maps();
        free_mapper_buffer();
    }
};
