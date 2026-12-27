// MIT License, see LICENSE
// C uses the same worker ABI and logical iteration numbers as C++. Generated
// tokens bypass preprocessing, so use C keywords instead of header macros.
static void omp_c_marker(Vec<Token>& out, SrcLoc loc, StringView name) {
    Token marker{};
    marker.kind = Tok::Ident;
    marker.sym = interner().intern(name);
    marker.line = loc.line;
    marker.col = loc.col;
    out.push_back(marker);
}

template<class Emit> static void omp_c_runtime(Emit& emit) {
    emit("typedef unsigned long long __ftl_omp_u64;");
    if (!lex_options.native_omp) return;
    auto function = [&](String declaration) {
        emit("extern " + declaration + " __attribute__((__nothrow__));");
    };
    function("void GOMP_warning(const char*,unsigned long)");
    function("void GOMP_error(const char*,unsigned long)");
    for (StringView name : {"atomic", "critical", "critical_name", "ordered"})
        for (StringView side : {"start", "end"})
            function("void GOMP_" + String(name) + "_" + String(side) + (name == "critical_name" ? "(void**)" : "(void)"));
    for (StringView decl : {"void GOMP_barrier(void)", "_Bool GOMP_single_start(void)",
            "void* GOMP_single_copy_start(void)", "void GOMP_single_copy_end(void*)",
            "unsigned GOMP_sections_start(unsigned)", "unsigned GOMP_sections_next(void)",
            "unsigned GOMP_sections2_start(unsigned,unsigned long*,void**)",
            "void GOMP_scope_start(unsigned long*)", "void GOMP_workshare_task_reduction_unregister(_Bool)",
            "_Bool GOMP_loop_start(long,long,long,long,long,long*,long*,unsigned long*,void**)",
            "_Bool GOMP_loop_ull_start(_Bool,__ftl_omp_u64,__ftl_omp_u64,__ftl_omp_u64,long,__ftl_omp_u64,"
                "__ftl_omp_u64*,__ftl_omp_u64*,unsigned long*,void**)",
            "_Bool GOMP_loop_ull_ordered_start(_Bool,__ftl_omp_u64,__ftl_omp_u64,__ftl_omp_u64,long,__ftl_omp_u64,"
                "__ftl_omp_u64*,__ftl_omp_u64*,unsigned long*,void**)",
            "void GOMP_sections_end_nowait(void)", "void GOMP_loop_end_nowait(void)",
            "_Bool GOMP_barrier_cancel(void)", "_Bool GOMP_cancel(int, _Bool)",
            "_Bool GOMP_cancellation_point(int)", "_Bool GOMP_loop_end_cancel(void)",
            "_Bool GOMP_sections_end_cancel(void)",
            "int omp_get_num_threads(void)", "int omp_get_thread_num(void)", "void omp_set_num_threads(int)",
            "int omp_get_num_teams(void)", "int omp_get_team_num(void)",
            "_Bool GOMP_teams4(unsigned,unsigned,unsigned,_Bool)",
            "void GOMP_target_data_ext(int,unsigned long,void**,unsigned long*,unsigned short*)",
            "void GOMP_target_end_data(void)",
            "void GOMP_target_update_ext(int,unsigned long,void**,unsigned long*,unsigned short*,unsigned,void**)",
            "void GOMP_target_enter_exit_data(int,unsigned long,void**,unsigned long*,unsigned short*,unsigned,void**)",
            "void GOMP_taskgroup_start(void)", "void GOMP_taskgroup_end(void)", "void GOMP_taskyield(void)",
            "void GOMP_taskwait(void)", "void GOMP_taskwait_depend(void**)", "void GOMP_taskwait_depend_nowait(void**)",
            "void GOMP_taskgroup_reduction_register(unsigned long*)",
            "void GOMP_taskgroup_reduction_unregister(unsigned long*)",
            "void GOMP_task_reduction_remap(unsigned long, unsigned long, void**)"})
        function(String(decl));
    for (String prefix : {String("GOMP_loop_ull_"), String("GOMP_loop_ull_ordered_")})
        for (String name : {String("static"), String("dynamic"), String("guided"), String("runtime")}) {
            String call = "_Bool " + prefix + name;
            function(call + "_start(_Bool, __ftl_omp_u64, __ftl_omp_u64, __ftl_omp_u64,"
                     + (name == "runtime" ? "" : "__ftl_omp_u64,") + "__ftl_omp_u64*, __ftl_omp_u64*)");
            function(call + "_next(__ftl_omp_u64*, __ftl_omp_u64*)");
        }
}

// Assert the type without evaluating a bound or stride a second time.
static String omp_c_integral(const String& value, bool pointer = false) {
    String classify = "__builtin_classify_type(" + value + ")";
    String valid = "(" + classify + " == 1 && sizeof(" + value + ") <= 8)";
    if (pointer) valid += " || " + classify + " == 5";
    return "_Static_assert(" + valid + ", \"expected integral OpenMP expression\");";
}

static String omp_c_limit(const String& type, bool lowest) {
    // FTLC native objects currently target x86-64 Linux (LP64).
    String number = lowest
        ? "char:((char)-1<0?-128:0), signed char:-128, short:-32768, int:(-2147483647-1), long:(-9223372036854775807L-1),"
          "long long:(-9223372036854775807LL-1), _Bool:0, unsigned char:0, unsigned short:0, unsigned:0,"
          "unsigned long:0, unsigned long long:0"
        : "char:((char)-1<0?127:255), signed char:127, short:32767, int:2147483647, long:9223372036854775807L,"
          "long long:9223372036854775807LL, _Bool:1, unsigned char:255, unsigned short:65535, unsigned:~0u,"
          "unsigned long:~0ul, unsigned long long:~0ull";
    String sign = lowest ? "-" : "";
    return "= _Generic((" + type + ")0, float:" + sign + "0x1.fffffep127f, double:" + sign
        + "0x1.fffffffffffffp1023, " + number + ");";
}
