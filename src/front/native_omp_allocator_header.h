// MIT License, see LICENSE
// Linux libgomp through GCC 16 supports eight allocator traits. Keep its
// types, allocation routines and handle ownership. Only translate the
// OpenMP 6.0 requests we can satisfy on the initial device.
static StringView omp_allocator_header(StringView s,String& owned) {
    if (s.find("_LIBGOMP_OMP_LOCK_DEFINED")==StringView::npos ||
        s.find("omp_atk_pin_device")!=StringView::npos ||
        s.find("omp_atk_preferred_device")!=StringView::npos ||
        s.find("omp_atk_target_access")!=StringView::npos) return s;
    usize key=s.find("} omp_alloctrait_key_t;");
    usize value=s.find("} omp_alloctrait_value_t;");
    usize decl=s.find("extern omp_allocator_handle_t omp_init_allocator ");
    if (!(key<value && value<decl) || decl==StringView::npos) return s;
    usize end=s.find(';',decl);
    if (end==StringView::npos) return s;
    String h(s.substr(0,key));
    h+=R"(
#ifdef __FTLC_OPENMP_SUBSET__
  , omp_atk_pin_device = 9, omp_atk_preferred_device = 10, omp_atk_target_access = 12
#endif
)";
    h+=s.substr(key,value-key);
    h+=R"(
#ifdef __FTLC_OPENMP_SUBSET__
  , omp_atv_single = 20, omp_atv_multiple = 21
#endif
)";
    h+=s.substr(value,decl-value);
    h+=R"(
#ifdef __FTLC_OPENMP_SUBSET__
extern omp_allocator_handle_t __ftl_omp_gnu_allocator(omp_memspace_handle_t,int,const omp_alloctrait_t*)
#ifdef __cplusplus
    noexcept __asm__("omp_init_allocator");
static inline omp_allocator_handle_t omp_init_allocator(
    omp_memspace_handle_t __space,int __n,const omp_alloctrait_t* __traits) noexcept
#else
    __asm__("omp_init_allocator") __attribute__((__nothrow__));
static inline __attribute__((__nothrow__)) omp_allocator_handle_t omp_init_allocator(
    omp_memspace_handle_t __space,int __n,const omp_alloctrait_t* __traits)
#endif
{
    if (__n<0 || __n>11 || (__n && !__traits)) return omp_null_allocator;
    unsigned __seen=0;
    int __count=0;
    omp_alloctrait_t __native[8];
    for (int __i=0;__i<__n;++__i) {
        unsigned __k=(unsigned)__traits[__i].key;
        if (!__k || __k>12 || __k==11 || (__seen & (1u<<__k))) return omp_null_allocator;
        __seen|=1u<<__k;
        if (__k<=8) {
            __native[__count++]=__traits[__i];
            continue;
        }
        omp_uintptr_t __v=__traits[__i].value;
        if (__v==(omp_uintptr_t)omp_atv_default) continue;
        if (!omp_is_initial_device() || __space>omp_low_lat_mem_space) return omp_null_allocator;
        if (__k==omp_atk_target_access) {
            if ((__v!=omp_atv_single && __v!=omp_atv_multiple) || omp_get_num_devices()!=0)
                return omp_null_allocator;
        } else if (__v!=(omp_uintptr_t)omp_get_initial_device()) return omp_null_allocator;
    }
    // The standard host memory spaces already allocate on the requested
    // device. pin_device selects placement, it does not imply pinned=true.
    // Preserve pinned, alignment, pool and fallback traits verbatim.
    return __ftl_omp_gnu_allocator(__space,__count,__count==__n ? __traits : __native);
}
#else
)";
    h+=s.substr(decl,end+1-decl);
    h+="\n#endif\n";
    h+=s.substr(end+1);
    owned=std::move(h);
    return owned;
}
