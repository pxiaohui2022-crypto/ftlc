// MIT License, see LICENSE
// Included in OmpTargetPlan. Resolve overloads using the language's own type
// checking, then reuse the ordinary section arithmetic for mapper fields.
    String mapper_id() {
        if (accept("default")) return "default";
        if (at(i)!=Tok::Ident) fatal(loc,"expected an OpenMP mapper identifier");
        return String(interner().name(in[i++].sym));
    }
    String mapper_name() {
        ++i;
        take(Tok::LParen);
        String name=mapper_id();
        take(Tok::RParen);
        return name;
    }
    void declare_mapper() {
        take(Tok::LParen);
        Mapper d;
        d.name="default";
        if (at(i+1)==Tok::Colon) {
            d.name=mapper_id();
            ++i;
        }
        auto type=expression(Tok::RParen);
        if (type.size()<2 || type.back().kind!=Tok::Ident)
            fatal(loc,"expected a type and an OpenMP mapper variable");
        d.formal=type.back().sym;
        type.pop_back();
        ++i;
        mode=Region;
        OmpDirectiveNames names{in,i,0};
        while (at(i)!=Tok::Ident || in[i].sym!=end) {
            if (!word(i,"map") || !clause(names)) fatal(loc,"expected OpenMP mapper map clause");
            if (at(i)==Tok::Comma) {
                ++i;
                if (!word(i,"map")) fatal(loc,"expected OpenMP mapper map clause");
            }
        }
        if (maps.empty() && iterated.empty()) fatal(loc,"OpenMP declare mapper requires a map clause");
        ++i;
        UnorderedSet<u32> fields;
        for (const auto& m:maps) {
            if (m.object[0].sym!=d.formal) fatal(loc,"expected the OpenMP mapper variable");
            if (m.object.size()==1 && m.dims.empty()) d.whole=true;
            else if (m.object.size()!=3 || m.object[1].kind!=Tok::Dot)
                fatal(loc,"expected an OpenMP mapper member or member section");
            if (!fields.insert(m.object.size()==1 ? 0 : m.object.back().sym).second)
                fatal(loc,"repeated OpenMP mapper member");
            if (!m.mapper.empty() && m.mapper!="default")
                fatal(loc,"only the default mapper may appear in a declare mapper clause");
        }
        for (const auto& group:iterated) {
            for (const auto& dim:group.dims) if (dim.var.sym==d.formal)
                fatal(loc,"OpenMP iterator hides the mapper variable");
            for (const auto& item:group.items) {
                if (item.object.size()<6 || item.object[0].sym!=d.formal || item.object[1].kind!=Tok::Dot
                    || item.object[2].kind!=Tok::Ident || item.object[3].kind!=Tok::LBrack
                    || item.object.back().kind!=Tok::RBrack || item.dims.empty())
                    fatal(loc,"expected a section of a pointer array member in an OpenMP mapper iterator");
                // Without a whole-record mapping the pointer slots must
                // still be in the component list, once per array.
                if (!d.whole && fields.insert(item.object[2].sym).second) {
                    Mapping member;
                    member.object.assign(item.object.begin(),item.object.begin()+3);
                    member.kind=member.transfer=0;
                    maps.push_back(std::move(member));
                }
            }
        }
        d.groups=std::move(iterated);
        d.fields=std::move(maps);
        d.stop=i;
        for (int depth=0;d.stop<in.size();++d.stop) {
            if (at(d.stop)==Tok::LBrace) ++depth;
            if (at(d.stop)==Tok::RBrace && --depth<0) break;
        }
        d.type="__ftl_mapper_type"+std::to_string(mappers->size());
        bool c=!lex_options.cxx;
        emit(c ? "typedef" : "using "+d.type+" =");
        copy(type);
        emit(c ? " "+d.type+";" : ";");
        if (c) {
            String k="__builtin_classify_type(*("+d.type+"*)0)";
            emit("_Static_assert("+k+"==12 || "+k+"==13,\"OpenMP mapper requires a record type\");");
        } else emit("static_assert(std::is_class_v<"+d.type+"> || std::is_union_v<"+d.type
                     +">,\"OpenMP mapper requires a record type\");");
        for (const auto& old:*mappers) if (old.name==d.name && old.stop==d.stop) {
            emit(c ? "_Static_assert(!__builtin_types_compatible_p("+d.type+","+old.type+"),"
                   : "static_assert(!std::is_same_v<"+d.type+","+old.type+">,");
            emit("\"duplicate OpenMP mapper for this type\");");
        }
        mappers->push_back(std::move(d));
    }
    bool visible(const Mapper& d,const Mapping& m) const {
        return i<d.stop && d.name==(m.mapper.empty() ? "default" : m.mapper);
    }
    usize mapper_capacity(const Mapping& m) const {
        if (!m.dims.empty()) {
            if (!m.mapper.empty()) fatal(loc,"arrays of OpenMP mapper objects are not supported");
            return 0;
        }
        usize extra=0;
        for (const auto& d:*mappers) if (visible(d,m))
            extra=max<usize>(extra,3*d.fields.size()+1);
        if (!extra && !m.mapper.empty() && m.mapper!="default") fatal(loc,"unknown OpenMP mapper '{}'",m.mapper);
        return extra;
    }
    void substitute(Vec<Token>& tokens,u32 formal) {
        usize first=out.size();
        bool member=false;
        for (const auto& t:tokens) {
            if (!member && t.kind==Tok::Ident && t.sym==formal) emit("(*__ftl_object)");
            else out.push_back(t);
            member=t.kind==Tok::Dot || t.kind==Tok::Arrow;
        }
        tokens.assign(out.begin()+first,out.end());
        out.resize(first);
    }
#include "front/native_omp_mapper_iterator.h"
    void row(String ptr,String size,String kind) {
        if (grow_mapper) grow_mapper_buffer();
        emit("__ftl_out_map[__ftl_map_count] = (void*)("+ptr+");"
             "__ftl_out_size[__ftl_map_count] = "+size+";"
             "__ftl_out_kind[__ftl_map_count++] = "+kind+";");
    }
    void scratch_row(String id) {
        row("__ftl_map["+id+"]","__ftl_sizes["+id+"]","__ftl_kinds["+id+"]");
    }
    int map_kind(int kind,unsigned mods) const {
        if ((mods&1) && kind) return kind | ((mods&2) ? 148 : 16);
        return (mods&2) ? 6 : kind;
    }
    int decay(const Mapping& outer,const Mapping& inner) const {
        if (outer.kind==7 || outer.kind==23) return outer.kind;
        int kind=(outer.transfer<0 ? outer.kind : outer.transfer)&inner.transfer&3;
        if (mode==Exit && !kind) return 23;
        if (mode==Update) return kind ? (outer.kind&~3)|kind : 0;
        return map_kind(kind,outer.modifiers|inner.modifiers);
    }
    void map_record(const Mapper& d,const Mapping& outer) {
        String n=std::to_string(d.fields.size());
        emit("{ "+d.type+"* __ftl_object=("+d.type+"*)__ftl_root;"
             "void* __ftl_map["+n+"]; unsigned long __ftl_sizes["+n+"]; unsigned short __ftl_kinds["+n+"];");
        for (usize j=0;j<d.fields.size();++j) {
            Mapping field=d.fields[j];
            field.kind=decay(outer,field);
            if (mode==Update && !field.kind) continue;
            substitute(field.object,d.formal);
            for (auto& dim:field.dims) {
                substitute(dim.low,d.formal);
                substitute(dim.length,d.formal);
            }
            String id=std::to_string(j);
            mapping(field,id);
            if (field.dims.empty()) continue;
            emit("enum { __ftl_ptr"+id+" = ");
            if (lex_options.cxx) {
                emit("std::is_pointer_v<std::remove_reference_t<decltype(");
                copy(field.object);
                emit(")>>");
            } else {
                emit("__builtin_types_compatible_p(__typeof__(");
                copy(field.object);
                emit("),__typeof__(&");
                copy(field.object);
                emit("[0]))");
            }
            emit(" };");
        }
        bool components=!d.whole && mode!=Update;
        if (components && mode!=Exit) {
            // GOMP_MAP_STRUCT is followed by the components in address
            // order, independent of the list order in the directive.
            emit("unsigned __ftl_log=0; while ((1UL<<__ftl_log)<__alignof__("+d.type+")) ++__ftl_log;");
            row("__ftl_root",n,"(__ftl_log<<8)|28");
        }
        if (components) emit("unsigned long __ftl_begin=__ftl_map_count;");
        for (usize j=0;j<d.fields.size();++j) {
            const auto& field=d.fields[j];
            if (mode==Update && !decay(outer,field)) continue;
            String id=std::to_string(j);
            if (field.dims.empty() || mode==Update) {
                if (!d.whole || field.object.size()==1 || mode==Update) scratch_row(id);
            } else if (!d.whole) {
                String member="__ftl_object->"+String(interner().name(field.object.back().sym));
                emit("if (__ftl_ptr"+id+") {");
                bool zero=mode!=Region;
                row("&"+member,zero ? "0" : "sizeof("+member+")",zero ? "783" : "768");
                emit("} else {");
                scratch_row(id);
                emit("}");
            }
        }
        if (components && d.fields.size()>1) emit(R"(
for (unsigned long j=__ftl_begin+1;j<__ftl_map_count;++j) {
    for (unsigned long k=j;k>__ftl_begin && (unsigned long)__ftl_out_map[k]<(unsigned long)__ftl_out_map[k-1];--k) {
        void* p=__ftl_out_map[k]; __ftl_out_map[k]=__ftl_out_map[k-1]; __ftl_out_map[k-1]=p;
        unsigned long z=__ftl_out_size[k]; __ftl_out_size[k]=__ftl_out_size[k-1]; __ftl_out_size[k-1]=z;
        unsigned short t=__ftl_out_kind[k]; __ftl_out_kind[k]=__ftl_out_kind[k-1]; __ftl_out_kind[k-1]=t;
    }
}
)");
        if (mode!=Update) for (usize j=0;j<d.fields.size();++j) {
            const auto& field=d.fields[j];
            if (field.dims.empty()) continue;
            String id=std::to_string(j);
            String member="__ftl_object->"+String(interner().name(field.object.back().sym));
            emit("if (__ftl_ptr"+id+") {");
            scratch_row(id);
            // The attach/detach size is the byte bias of the section, not
            // the transfer length. Pointer alignment is 8 on this backend.
            row("&"+member,"(unsigned long)__ftl_map["+id+"]-(unsigned long)"+member,mode==Exit ? "849" : "848");
            emit("}");
        }
        for (const auto& group:d.groups) iterator_members(group,d.formal,outer);
        emit("}");
    }
    void map_object(const Mapping& m) {
        bool c=!lex_options.cxx;
        emit("{ void* __ftl_map[1]; unsigned long __ftl_sizes[1]; unsigned short __ftl_kinds[1];");
        mapping(m,"0");
        emit("void* __ftl_root=__ftl_map[0];");
        auto match=[&](const Mapper& d) {
            emit(c ? "__builtin_types_compatible_p(__typeof__(" : "std::is_same_v<std::remove_cvref_t<decltype((");
            copy(m.object);
            emit(c ? "),"+d.type+")" : "))>,"+d.type+">");
        };
        if (!m.mapper.empty() && m.mapper!="default") {
            emit(c ? "_Static_assert(0" : "static_assert(false");
            for (const auto& d:*mappers) if (visible(d,m)) { emit(" || "); match(d); }
            emit(",\"OpenMP mapper type does not match map item\");");
        }
        for (usize k=mappers->size();k;) {
            const auto& d=(*mappers)[--k];
            if (!visible(d,m)) continue;
            emit("if (");
            match(d);
            emit(")");
            map_record(d,m);
            emit("else");
        }
        emit("{");
        scratch_row("0");
        emit("}}");
    }
