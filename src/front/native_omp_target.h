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
template<class F> static void __ftl_omp_worker_target(void* p) {
    void** a = static_cast<void**>(p);
    (*static_cast<F*>(a[0]))();
}
template<class F> static void __ftl_omp_run_target(int dev, unsigned long n, void** data,
        unsigned long* sizes, unsigned short* kinds, unsigned flags, void** deps, unsigned limit, F f) {
    // The runtime copies a deferred task's firstprivate arguments before
    // returning. A pointer to an automatic closure alone would dangle.
    unsigned log = 0;
    while ((1UL << log) < alignof(F)) ++log;
    data[0] = (void*)&f;
    sizes[0] = sizeof(F);
    kinds[0] = (log << 8) | 12;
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
    bool dist_schedule = false;
    Vec<Token> device, test, lo, hi, limit, chunk;
    struct Mapping {
        Vec<Token> object, low, length;
        int kind;
        bool section = false;
    };
    Vec<Mapping> maps, deps;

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
        int depth = 0;
        while (depth || (at(i) != stop && at(i) != other)) {
            Tok k = at(i);
            if (k == Tok::Eof || (k == Tok::Ident && in[i].sym == end) || k == Tok::Semi || k == Tok::LBrace)
                fatal(loc, "unterminated OpenMP target expression");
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
    void items(int kind, bool depend) {
        for (;;) {
            if (at(i) != Tok::Ident) fatal(loc, "expected OpenMP map list item");
            Mapping m;
            m.kind = kind;
            usize start = i++;
            for (;;) {
                if (at(i) == Tok::Arrow || at(i) == Tok::Dot || at(i) == Tok::ColonColon) {
                    ++i;
                    take(Tok::Ident);
                } else if (at(i) == Tok::LBrack) {
                    usize open = i++;
                    auto a = expression(Tok::Colon,Tok::RBrack,true);
                    if (at(i) == Tok::Colon) {
                        m.object = Vec<Token>(in.begin()+start,in.begin()+open);
                        m.section = true;
                        m.low = std::move(a);
                        ++i;
                        m.length = expression(Tok::RBrack,Tok::Eof,true);
                        take(Tok::RBrack);
                        break;
                    }
                    if (a.empty()) fatal(loc, "empty OpenMP map subscript");
                    take(Tok::RBrack);
                } else break;
            }
            if (!m.section) m.object = Vec<Token>(in.begin()+start,in.begin()+i);
            (depend ? deps : maps).push_back(std::move(m));
            if (at(i) != Tok::Comma) break;
            ++i;
        }
        take(Tok::RParen);
    }
    bool clause(bool parallel, Vec<Token>& condition) {
        if (teams && lo.empty() && accept("num_teams")) {
            take(Tok::LParen);
            lo = expression(Tok::RParen, Tok::Colon);
            if (at(i) == Tok::Colon) ++i, hi = expression(Tok::RParen);
            take(Tok::RParen);
        } else if ((teams || mode == Region) && limit.empty() && accept("thread_limit")) {
            take(Tok::LParen);
            limit = expression(Tok::RParen);
            take(Tok::RParen);
        } else if (distribute && !dist_schedule && accept("dist_schedule")) {
            dist_schedule = true;
            take(Tok::LParen);
            if (!accept("static")) fatal(loc, "expected OpenMP dist_schedule(static)");
            if (at(i) == Tok::Comma) ++i, chunk = expression(Tok::RParen);
            take(Tok::RParen);
        } else if (!mode) return false;
        else if (device.empty() && accept("device")) {
            take(Tok::LParen);
            if (accept("device_num")) take(Tok::Colon);
            device = expression(Tok::RParen);
            take(Tok::RParen);
        } else if (word(i,"if") && !word(i+2,"parallel") && !word(i+2,"simd")) {
            if (!test.empty()) fatal(loc, "repeated OpenMP target condition");
            ++i;
            take(Tok::LParen);
            bool specific = accept("target");
            if (specific) {
                if (mode == Enter && !accept("enter")) fatal(loc,"expected target enter data");
                if (mode == Exit && !accept("exit")) fatal(loc,"expected target exit data");
                if (mode == Update && !accept("update")) fatal(loc,"expected target update");
                if ((mode == Data || mode == Enter || mode == Exit) && !accept("data")) fatal(loc,"expected target data");
                take(Tok::Colon);
            }
            test = expression(Tok::RParen);
            if (parallel && !specific) condition = test;
            take(Tok::RParen);
        } else if (!nowait && mode != Data && accept("nowait")) nowait = true;
        else if (mode != Data && accept("depend")) {
            take(Tok::LParen);
            int kind = accept("in") ? 0 : accept("inout") || accept("out") ? 1 : -1;
            if (kind < 0) fatal(loc, "unsupported OpenMP target dependency kind");
            take(Tok::Colon);
            items(kind, true);
        } else if (mode == Update && (word(i,"to") || word(i,"from"))) {
            int t = accept("to") ? 1 : 2;
            if (t == 2) ++i;
            take(Tok::LParen);
            items(t, false);
        } else if (mode != Update && accept("map")) {
            take(Tok::LParen);
            int modifier = 0;
            while (at(i+1) == Tok::Comma && (word(i,"always") || word(i,"present"))) {
                modifier |= word(i,"always") ? 16 : 132;
                i += 2;
            }
            int t = 3;
            bool explicit_kind = at(i+1) == Tok::Colon;
            if (explicit_kind) {
                t = accept("to") ? 1 : accept("from") ? 2 : accept("tofrom") ? 3 : accept("alloc") ? 0
                    : accept("release") ? 23 : accept("delete") ? 7 : -1;
                take(Tok::Colon);
            }
            if (t < 0 || (mode == Enter && (t != 0 && t != 1)) || (mode == Exit && t != 2 && t != 23 && t != 7)
                || (mode != Exit && t > 3) || (modifier && (!explicit_kind || t > 3)))
                fatal(loc,"invalid OpenMP target map kind");
            items(t | modifier, false);
        } else return false;
        return true;
    }
    void value(const Vec<Token>& v, StringView otherwise) {
        if (!v.empty()) { emit("("); copy(v); emit(")"); }
        else emit(otherwise);
    }
    void address(const Mapping& m, String index) {
        emit("(void*)&(");
        copy(m.object);
        if (m.section) emit("[" + index + "]");
        emit(")");
    }
    bool begin() {
        if (!mode && !teams) return false;
        if (mode && !lex_options.cxx) fatal(loc, "OpenMP target requires C++ in this backend");
        if (teams && !lex_options.cxx) fatal(loc, "OpenMP teams requires C++ in this backend");
        if (mode) {
            bool region = mode == Region;
            if (!region && maps.empty()) fatal(loc, "missing OpenMP target data mapping");
            String count = std::to_string(maps.size()+region);
            emit("int __ftl_device = ");
            if (!test.empty()) { value(test,"0"); emit(" ? "); }
            value(device,"-1");
            if (!test.empty()) emit(" : -2");
            emit(";");
            if (!device.empty()) emit("if (__ftl_device == -1) __ftl_device = -2;");
            emit("void* __ftl_map[" + count + "]; unsigned long __ftl_sizes[" + count
                 + "]; unsigned short __ftl_kinds[" + count + "];");
            usize k = region;
            for (const auto& m : maps) {
                String id = std::to_string(k++), off = "__ftl_lower"+id;
                if (m.section) {
                    emit("const auto " + off + " = ");
                    value(m.low,"0");
                    emit(";");
                }
                emit("__ftl_map[" + id + "] = ");
                address(m,off);
                emit("; __ftl_sizes[" + id + "] = sizeof(");
                copy(m.object);
                if (m.section) emit("[0]");
                emit(")");
                if (m.section) {
                    emit(" * ");
                    if (!m.length.empty()) value(m.length,"0");
                    else {
                        emit("(std::extent_v<std::remove_reference_t<decltype(");
                        copy(m.object);
                        emit(")>> - " + off + ")");
                    }
                }
                emit("; __ftl_kinds[" + id + "] = " + std::to_string(m.kind) + ";");
            }
            if (!deps.empty()) {
                usize writes = 0;
                for (const auto& d : deps) writes += d.kind;
                emit("void* __ftl_target_deps[] = {(void*)" + std::to_string(deps.size())
                     + ", (void*)" + std::to_string(writes) + ",");
                for (int kind : {1,0}) for (const auto& d : deps) if (d.kind == kind) {
                    emit("(void*)&(");
                    copy(d.object);
                    if (d.section) { emit("["); value(d.low,"0"); emit("]"); }
                    emit("),");
                }
                emit("};");
            }
            String args = "(__ftl_device," + count + ",__ftl_map,__ftl_sizes,__ftl_kinds";
            String flags = "," + std::to_string((mode==Exit ? 2 : 0) + nowait) +
                           (deps.empty() ? ",nullptr" : ",__ftl_target_deps");
            if (mode == Data) emit("GOMP_target_data_ext" + args + ");");
            else if (!region) {
                emit((mode == Update ? "GOMP_target_update_ext" : "GOMP_target_enter_exit_data") + args + flags + ");");
                return true;
            } else {
                emit("__ftl_omp_run_target" + args + flags + ",");
                if (teams) emit("0");
                else value(limit,"0");
                emit(", [&,__ftl_omp_target_marker");
                UnorderedSet<u32> seen;
                for (const auto& m : maps) if (seen.insert(m.object[0].sym).second) {
                    emit(", &");
                    out.push_back(m.object[0]);
                }
                emit("]() mutable {");
            }
        }
        if (teams) {
            emit("const unsigned __ftl_teams = ");
            value(lo,"0");
            emit(", __ftl_limit = ");
            value(limit,"0");
            emit(";");
            if (nested) {
                emit("const unsigned __ftl_upper = ");
                value(hi,"__ftl_teams");
                emit("; bool __ftl_first = true;"
                     "while (GOMP_teams4(__ftl_teams,__ftl_upper,__ftl_limit,__ftl_first)) {__ftl_first=false;");
            } else emit("__ftl_omp_run_teams(__ftl_teams,__ftl_limit,[&]() {");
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
    void close() {
        if (distribute) emit("}");
        if (teams) emit(nested ? "}" : "});");
        if (mode == Region) emit("});");
        if (mode == Data) emit("GOMP_target_end_data();");
    }
};
