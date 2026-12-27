// MIT License, see LICENSE
// The clause binds the allocator in the encountering context. The worker
// then allocates each private object in its own declaration scope.
static constexpr StringView omp_alloc_task_runtime = R"(
// A task firstprivate copy must be made at encounter time, and its copy
// constructor must run in the selected storage. The source only borrows.
template<class T> struct __ftl_omp_task_alloc {
    using E=std::remove_all_extents_t<T>;
    T* p;
    unsigned long handle, alignment;
    bool owned;
    __ftl_omp_task_alloc(T* src,unsigned long h,unsigned long a)
        : p(src),handle(h),alignment(a<alignof(T)?alignof(T):a),owned(false) {}
    __ftl_omp_task_alloc(const __ftl_omp_task_alloc& src)
        : handle(src.handle),alignment(src.alignment),owned(true) {
        p=(T*)__ftl_omp_aligned_alloc(alignment,sizeof(T),handle);
        if (!p) __builtin_trap();
        for (unsigned long k=0;k<sizeof(T);k+=sizeof(E)) {
            E* from=(E*)((unsigned char*)src.p+k);
            void* dst=(unsigned char*)p+k;
            if constexpr (std::is_constructible_v<E,const E&>) ::new(dst) E((const E&)*from);
            else ::new(dst) E(*from);
        }
    }
    ~__ftl_omp_task_alloc() {
        if (!owned) return;
        for (unsigned long k=sizeof(T);k;k-=sizeof(E))
            ((E*)((unsigned char*)p+k-sizeof(E)))->~E();
        __ftl_omp_free(p,handle);
    }
};
)";

template<class Emit> struct OmpAllocatePlan {
    const Vec<Token>& in;
    Vec<Token>& out;
    usize& i;
    SrcLoc loc;
    u32 end;
    Emit& emit;
    struct Spec {
        Vec<Token> allocator, alignment, variables;
        String handle, align;
        bool local=false;
        String allocator_arg() const { return handle.empty() ? "0UL" : "(unsigned long)"+handle; }
        String align_arg() const { return align.empty() ? "1UL" : align; }
    };
    Vec<Spec> specs;
    Tok at(usize p) const { return p < in.size() ? in[p].kind : Tok::Eof; }
    bool word(StringView s) const {
        return at(i)==Tok::Ident && interner().name(in[i].sym)==s;
    }
    bool done() const { return at(i)==Tok::Ident && in[i].sym==end; }
    bool accept(Tok t) {
        if (at(i)!=t) return false;
        ++i;
        return true;
    }
    void take(Tok t) {
        if (!accept(t)) fatal(loc, "invalid OpenMP allocate clause");
    }
    void copy(const Vec<Token>& x) { out.insert(out.end(),x.begin(),x.end()); }
    Vec<Token> expression(Tok stop) {
        usize start=i;
        int level=0;
        while (level || at(i)!=stop) {
            Tok t=at(i);
            if (done() || t==Tok::Eof || t==Tok::Semi || t==Tok::LBrace)
                fatal(loc,"unterminated OpenMP allocation expression");
            level+=(t==Tok::LParen || t==Tok::LBrack)-(t==Tok::RParen || t==Tok::RBrack);
            if (level<0) fatal(loc,"unbalanced OpenMP allocation expression");
            ++i;
        }
        if (i==start) fatal(loc,"empty OpenMP allocation expression");
        return Vec<Token>(in.begin()+start,in.begin()+i);
    }
    void modifier(Spec& spec) {
        bool alignment=word("align");
        if (!alignment && !word("allocator")) fatal(loc,"invalid OpenMP allocate modifier");
        Vec<Token>& arg=alignment ? spec.alignment : spec.allocator;
        if (!arg.empty()) fatal(loc,"repeated OpenMP allocate modifier");
        ++i;
        take(Tok::LParen);
        arg=expression(Tok::RParen);
        take(Tok::RParen);
    }
    const Spec* find(u32 name) const {
        for (const auto& s:specs) for (const auto& v:s.variables)
            if (v.sym==name) return &s;
        return nullptr;
    }
    void parse(bool directive) {
        take(Tok::LParen);
        specs.push_back({});
        auto& spec=specs.back();
        if (!directive) {
            if ((word("allocator") || word("align")) && at(i+1)==Tok::LParen) {
                do { modifier(spec); } while (accept(Tok::Comma));
                take(Tok::Colon);
            } else if (at(i)!=Tok::Ident || (at(i+1)!=Tok::Comma && at(i+1)!=Tok::RParen)) {
                spec.allocator=expression(Tok::Colon);
                ++i;
            }
        }
        do {
            if (done() || at(i)!=Tok::Ident) fatal(loc,"expected an OpenMP allocate variable");
            if (find(in[i].sym)) fatal(loc,"repeated OpenMP allocate variable");
            spec.variables.push_back(in[i++]);
        } while (accept(Tok::Comma));
        take(Tok::RParen);
        if (directive) {
            while (!done()) {
                accept(Tok::Comma);
                modifier(spec);
            }
            ++i;
        }
        if (spec.allocator.size()==1 && spec.allocator[0].kind==Tok::IntLit)
            fatal(loc,"expected an OpenMP allocator handle");
        if (!directive && !spec.allocator.empty())
            spec.handle="__ftl_alloc_handle"+std::to_string(specs.size());
        if (!directive && !spec.alignment.empty())
            spec.align="__ftl_alloc_align"+std::to_string(specs.size());
    }
    template<class Eligible> void prepare(Eligible eligible) {
        for (const auto& s:specs) {
            for (const auto& v:s.variables)
                if (!eligible(v.sym)) fatal(v.loc(),"OpenMP allocate requires a clause that privatizes the variable");
            if (!s.align.empty()) {
                emit("enum { "+s.align+" = (");
                copy(s.alignment);
                emit(") };");
                emit(lex_options.cxx ? "static_assert(" : "_Static_assert(");
                emit(s.align+">0 && !("+s.align+" & ("+s.align+"-1)),"
                     "\"OpenMP allocation alignment must be a positive constant power of two\");");
            }
            if (s.handle.empty() || s.local) continue;
            emit(lex_options.cxx ? "static_assert(std::is_same_v<std::remove_cvref_t<decltype(("
                                 : "_Static_assert(__builtin_types_compatible_p(__typeof__((");
            copy(s.allocator);
            emit(lex_options.cxx ? "))>,omp_allocator_handle_t>,\"expected an OpenMP allocator handle\");"
                                 : ")),omp_allocator_handle_t),\"expected an OpenMP allocator handle\");");
            emit((lex_options.cxx ? "const auto " : "__auto_type ") + s.handle + " = (");
            copy(s.allocator);
            emit(");");
        }
    }
    void capture() {
        for (const auto& s:specs) if (!s.handle.empty()) emit(", " + s.handle);
    }
    void bind(Token var, bool directive=false, String storage={}) {
        const Spec* s=find(var.sym);
        if (!s) return;
        Token marker=var;
        marker.sym=interner().intern(directive ? "__ftl.omp.allocate" : "__ftl.omp.allocate.private");
        marker.suffix=!s->allocator.empty();
        out.push_back(marker);
        emit("(");
        if (!storage.empty()) var.sym=interner().intern(storage);
        out.push_back(var);
        emit(",");
        if (!s->handle.empty()) emit(s->handle);
        else if (s->allocator.empty()) emit("0UL");
        else copy(s->allocator);
        emit(",");
        if (!s->align.empty()) emit(s->align);
        else if (s->alignment.empty()) emit("1UL");
        else copy(s->alignment);
        emit(");");
    }
    void directive() {
        parse(true);
        for (const auto& v:specs.front().variables) bind(v,true);
    }
#include "front/native_omp_uses_allocators.h"
};
