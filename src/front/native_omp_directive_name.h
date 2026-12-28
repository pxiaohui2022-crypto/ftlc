// MIT License, see LICENSE
// OpenMP 6.0 section 19.2. Select the constituent first,
// then split a clause on that constituent, not on its enclosing directive.
struct OmpDirectiveNames {
    enum : unsigned {
        Target=1, Teams=2, Distribute=4, Parallel=8, For=16, Simd=32,
        Loop=64, Sections=128, Single=256, Scope=512, Masked=1024
    };
    const Vec<Token>& in;
    usize& i;
    unsigned present;
    static constexpr StringView names[] = {
        "target","teams","distribute","parallel","for","simd","loop","sections","single","scope","masked"
    };

    unsigned read(unsigned allowed) const {
        usize start=i, p=start;
        unsigned selected=0, remaining=present;
        bool match=true;
        while (p+1<in.size()) {
            StringView name;
            if (in[p].kind==Tok::Ident) name=interner().name(in[p].sym);
            else if (in[p].kind==Tok::KwFor) name="for";
            else return 0;
            unsigned bit=0;
            for (usize j=0;j<sizeof(names)/sizeof(names[0]);++j)
                if (name==names[j]) { bit=1u<<j; break; }
            if (!bit) return 0; // A list item can itself be named "teams".
            if (p==start) remaining &= ~(bit-1);
            if (!(remaining&bit) || (remaining&(bit-1))) match=false;
            remaining &= ~bit;
            selected |= bit;
            if (in[++p].kind==Tok::Colon) {
                if (!match || !(selected&allowed))
                    fatal(in[start].loc(),"invalid OpenMP directive-name modifier for this clause");
                i=p+1;
                return selected&allowed;
            }
        }
        return 0;
    }
};
