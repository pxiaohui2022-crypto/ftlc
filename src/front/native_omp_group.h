// MIT License, see LICENSE
// Each initial thread owns one table of groupprivate objects. A worker's
// TLS holds only the binding, shared by C and C++ translation units. Data
// in the table is shared by every descendant thread of that initial thread.
template<class Emit> static void omp_group_runtime(Emit& emit,bool c) {
    emit(R"(
struct __ftl_omp_slot {
    struct __ftl_omp_slot *next;
    void *key, *value;
};
struct __ftl_omp_group { struct __ftl_omp_slot *head; };
)");
    emit(c ? "_Thread_local " : "thread_local ");
    emit(R"(
struct __ftl_omp_group *__ftl_omp_group_root;
static void* __ftl_omp_group_address(void *key,unsigned long size,unsigned long alignment) {
    struct __ftl_omp_group *g=__ftl_omp_group_root;
    if (!g) return key;
    struct __ftl_omp_slot *head,*node=0;
    __atomic_load(&g->head,&head,2);
    for (;;) {
        for (struct __ftl_omp_slot *s=head;s;s=s->next) {
            if (s->key==key) {
                if (node)
)");
    emit(c ? "__ftl_omp_c_red_free(node);" : "__ftl_omp_red_free(node);");
    emit(R"(
                return s->value;
            }
        }
        if (!node) {
            if (size>~0UL-sizeof(*node)-alignment) __builtin_trap();
            node=(struct __ftl_omp_slot*)
)");
    emit(c ? "__ftl_omp_c_red_alloc" : "__ftl_omp_red_alloc");
    emit(R"(
            (8,sizeof(*node)+alignment+size);
            if (!node) __builtin_trap();
            node->key=key;
            node->value=(void*)(((unsigned long)(node+1)+alignment-1)&(0UL-alignment));
        }
        node->next=head;
        if (__atomic_compare_exchange(&g->head,&head,&node,0,4,2)) return node->value;
    }
}
static void __ftl_omp_group_free(struct __ftl_omp_group *g) {
    while (g->head) {
        struct __ftl_omp_slot *s=g->head;
        g->head=s->next;
)");
    emit(c ? "__ftl_omp_c_red_free(s);" : "__ftl_omp_red_free(s);");
    emit("} }");
}
