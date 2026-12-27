// MIT License, see LICENSE
// GNU x86-64 vector function ABI. The characteristic type selects the
// default number of lanes, while each argument has its own register width.
struct DeclareSimd {
    const Func* src;
    Function* scalar;
    const OmpSimdDecl& d;
    char isa;
    bool masked;
    u32 lanes;
    Ty characteristic;
    u32 unit;
    bool sret = false;
    struct Input {
        Ty elem, reg;
        u32 start, count;
    };
    Vec<Input> inputs;
    Function* fn = nullptr;

    u32 bytes(Ty elem) const {
        bool fp = elem == Ty::F32 || elem == Ty::F64;
        return isa == 'e' ? 64 : isa == 'b' || (isa == 'c' && !fp) ? 16 : 32;
    }
    Ty reg_ty(u32 n) const { return n > 32 ? Ty::V512 : n > 16 ? Ty::V256 : Ty::V128; }
    Ty reg(Ty elem) const {
        u32 n = min(bytes(elem),lanes*ty_size(elem));
        return elem == Ty::F64 && n == 16 ? Ty::V2F64 : reg_ty(n);
    }
    void input(Ty elem, bool varying, u32 limit = 0) {
        u32 n = lanes*ty_size(elem);
        Ty t = !varying ? elem : limit ? reg_ty(min(limit,n)) : reg(elem);
        u32 count = varying && n > ty_size(t) ? n / ty_size(t) : 1;
        inputs.push_back({elem,t,u32(fn->params.size()),count});
        for (u32 k=0;k<count;++k) fn->params.push_back(t);
    }
    void signature() {
        Ty result = scalar->ret_ty;
        if (result != Ty::None) {
            sret = ty_size(result)*lanes > bytes(result);
            if (sret) fn->params.push_back(Ty::I64);
            fn->ret_ty = sret ? Ty::I64 : reg(result);
        }
        for (usize k=0;k<d.params.size();++k)
            input(scalar->params[k], d.params[k].kind == 'v');
        if (masked) {
            // AVX-512 supplies one bitset per characteristic vector.
            // Earlier variants pass full-width lane masks. In particular,
            // AVX1 uses XMM for integers, even when floats use YMM.
            if (isa == 'e') {
                for (u32 j = 0; j < lanes; j += 64/unit) input(Ty::I32, false);
            } else input(unit == 4 ? Ty::I32 : Ty::I64, true, bytes(characteristic));
        }
    }
    // Pure homogeneous arithmetic is already a lane-wise expression.
    // Preserve every operator and rounding point; never introduce FMA.
    Inst* arithmetic(IRBuilder& b, Expr* e, const Vec<Inst*>& args) const {
        if (!e || !e->ty->is_float() || e->ty->size != unit || e->ty->vol) return nullptr;
        auto packed = [&](Op op, InitList<Inst*> values) {
            Inst* x = b.make(op, fn->ret_ty, values);
            if (fn->ret_ty != Ty::V2F64) x->mem = scalar->ret_ty;
            return x;
        };
        if (e->kind == ExprKind::Var) {
            for (usize k=0;k<src->params.size();++k) if (src->params[k] == e->var) {
                const auto& a = inputs[k];
                Inst* x = args[a.start];
                if (d.params[k].kind == 'u') {
                    if (isa == 'c') return nullptr; // Register broadcasts require AVX2.
                    return packed(Op::Splat,{x});
                }
                return a.count == 1 && a.reg == fn->ret_ty ? x : nullptr;
            }
            return nullptr;
        }
        if (e->kind == ExprKind::Float) {
            if (isa == 'c') return nullptr;
            Inst* x = b.make(Op::FConst, scalar->ret_ty);
            x->fimm = e->fval;
            return packed(Op::Splat,{x});
        }
        if (e->kind == ExprKind::Cast) return arithmetic(b,e->a,args);
        Op op;
        switch (e->kind) {
            case ExprKind::Add: op = Op::FAdd; break;
            case ExprKind::Sub: op = Op::FSub; break;
            case ExprKind::Mul: op = Op::FMul; break;
            case ExprKind::Div: op = Op::FDiv; break;
            default: return nullptr;
        }
        Inst* x = arithmetic(b,e->a,args);
        Inst* y = arithmetic(b,e->b,args);
        return x && y ? packed(op,{x,y}) : nullptr;
    }
    void body() {
        Block* entry = fn->new_block();
        IRBuilder b(*fn,entry);
        Vec<Inst*> args;
        for (Ty t : fn->params) {
            Inst* a = b.make(Op::Arg,t);
            a->imm = i64(args.size());
            args.push_back(a);
        }
        if (!sret && !masked && (scalar->ret_ty == Ty::F64 || scalar->ret_ty == Ty::F32)
            && lanes*unit == ty_size(fn->ret_ty)) {
            Stmt* s = src->body;
            while (s && s->kind == StmtKind::Block && s->clist().size() == 1) s = s->clist()[0];
            if (s && s->kind == StmtKind::Return) {
                if (Inst* v = arithmetic(b,s->expr,args)) {
                    b.make(Op::Ret,Ty::None,{v});
                    return;
                }
                while (entry->insts.size() > args.size()) entry->erase_at(entry->insts.size()-1);
            }
        }
        auto storage = [&](u32 size) {
            Inst* p = b.make(Op::Alloca,Ty::I64);
            p->imm = size;
            p->set_align(16);
            return p;
        };
        Vec<Inst*> slots;
        for (const auto& a : inputs) {
            if (!is_vec_ty(a.reg)) slots.push_back(args[a.start]);
            else {
                Inst* p = storage(a.count*ty_size(a.reg));
                for (u32 k=0;k<a.count;++k) b.store(a.reg,b.offset(p,k*ty_size(a.reg)),args[a.start+k]);
                slots.push_back(p);
            }
        }
        Inst* result = sret ? args[0] : fn->ret_ty == Ty::None ? nullptr : storage(ty_size(fn->ret_ty));
        if (result && !sret) {
            // Inactive lanes have unspecified results. Initialize their
            // private storage without reading any inactive input pointers.
            for (u32 k=0;k<ty_size(fn->ret_ty);k+=8) b.store(Ty::I64,b.offset(result,k),b.constant(Ty::I64,0));
        }
        Block* cur = entry;
        for (u32 j=0;j<lanes;++j) {
            Block* done = nullptr;
            if (masked) {
                IRBuilder pred(*fn,cur);
                Ty m = inputs.back().elem;
                Inst* mask = slots.back();
                if (isa == 'e') {
                    mask = slots[d.params.size() + j/(64/unit)];
                    mask = pred.make(Op::And,m,{mask,pred.constant(m,1 << (j%(64/unit)))});
                } else mask = pred.load(m,m,pred.offset(mask,j*unit));
                Block* active = fn->new_block();
                done = fn->new_block();
                pred.branch(pred.cmp(Op::Ne,mask,pred.constant(m,0)),active,done);
                cur = active;
            }
            IRBuilder lane(*fn,cur);
            Inst* call = fn->new_inst(Op::Call,scalar->ret_ty);
            call->callee = scalar;
            for (usize k=0;k<d.params.size();++k) {
                const auto& p = d.params[k];
                Ty t = inputs[k].elem;
                Inst* x = slots[k];
                if (p.kind == 'v') x = lane.load(t,t,lane.offset(x,j*ty_size(t)));
                if (p.kind == 'l' && j) {
                    Inst* delta = lane.constant(t,i64(j*u64(p.step)));
                    if (p.stride >= 0) {
                        Inst* stride = slots[p.stride];
                        if (stride->ty != t) {
                            Op cast = t == Ty::I32 ? Op::Trunc
                                : src->ty->params[p.stride]->is_unsigned() ? Op::ZExt : Op::SExt;
                            stride = lane.make(cast,t,{stride});
                        }
                        delta = lane.make(Op::Mul,t,{stride,delta});
                    }
                    x = lane.make(Op::Add,t,{x,delta});
                }
                call->ops.push_back(x);
            }
            lane.put(call);
            if (result) lane.store(scalar->ret_ty,lane.offset(result,j*ty_size(scalar->ret_ty)),call);
            if (done) lane.branch(nullptr,done), cur = done;
        }
        IRBuilder exit(*fn,cur);
        if (!result) exit.make(Op::Ret,Ty::None);
        else exit.make(Op::Ret,Ty::None,{sret ? result : exit.load(fn->ret_ty,fn->ret_ty,result)});
    }
};

static void lower_declare_simd(const Program& prog, Module& mod, Func* src, Function* scalar) {
    if (!target_is_x64 || !target_os_unix) fatal(src->loc,"OpenMP declare simd requires x86-64 ELF");
    const auto name = prog.native_cxx_names.find(src);
    const String& symbol = name == prog.native_cxx_names.end() ? scalar->name : name->second;
    auto valid = [](Type* t) { return (t->is_integer() || t->is_ptr() || t->is_float())
        && (t->size == 4 || t->size == 8); };
    if ((src->ty->base->kind != TypeKind::Void && !valid(src->ty->base))
        || any_of(src->ty->params,[&](Type* t) { return !valid(t); }))
        fatal(src->loc,"unsupported OpenMP declare simd scalar type");
    for (OmpSimdDecl* d=src->declare_simd;d;d=d->next) {
        Ty characteristic = scalar->ret_ty;
        Vec<Function::SimdVariant::Arg> args;
        String sig;
        for (usize k=0;k<d->params.size();++k) {
            const auto& p = d->params[k];
            if (characteristic == Ty::None && p.kind == 'v') characteristic = scalar->params[k];
            args.push_back({p.kind,p.stride < 0 ? p.step : 0});
            sig += p.kind;
            if (p.kind == 'l') {
                if (p.stride >= 0) sig += "s" + std::to_string(p.stride);
                else if (p.step < 0) sig += "n" + std::to_string(0-u64(p.step));
                else if (p.step != 1) sig += std::to_string(p.step);
            }
            if (p.align) sig += "a" + std::to_string(p.align);
        }
        if (characteristic == Ty::None) characteristic = Ty::I32;
        for (char isa : StringView("bcde")) for (char branch : StringView("NM")) {
            if (d->branch && d->branch != branch) continue;
            DeclareSimd v{src,scalar,*d,isa,branch=='M',d->length,characteristic,ty_size(characteristic)};
            if (!v.lanes) v.lanes = v.bytes(characteristic)/v.unit;
            String encoded = String("_ZGV") + isa + branch + std::to_string(v.lanes) + sig + "_" + symbol;
            bool seen = false;
            for (auto* old=scalar->simd_variants;old;old=old->next) seen |= old->fn->name == encoded;
            if (seen) continue;
            Function* fn = v.fn = arena().make<Function>();
            fn->name = std::move(encoded);
            fn->undefined = scalar->undefined;
            fn->raises_isa = true;
            fn->target_isa = Sse2 | (isa == 'b' ? 0 : Avx) | (isa >= 'd' ? Avx2 : 0) | (isa == 'e' ? Avx512 : 0);
            fn->avx512_target = isa == 'e';
            v.signature();
            scalar->simd_variants = arena().make<Function::SimdVariant>(
                Function::SimdVariant{fn,args,v.lanes,isa,v.masked,scalar->simd_variants});
            if (!fn->undefined) {
                v.body();
                mod.funcs.push_back(fn);
                mod.host_exports.push_back({fn,fn->name});
            }
        }
    }
}
