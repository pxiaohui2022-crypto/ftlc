// Compile as C++20. Each BAD_* case must be rejected separately.
template<class T> using L = T&;
template<class T> using R = T&&;
template<class T> struct Box {
    T a, b;
    explicit operator T*() { return &a; }
    explicit operator T&() { return a; }
    explicit operator T&&() { return static_cast<T&&>(b); }
};
template<class T> int check(Box<T>& x) {
    x.operator L<T>() = 7;
    T&& moved = x.operator R<T>();
    if (&moved != &x.b || x.a != 7 || x.b != 3) return 1;
    if (x.operator T*() != &x.a) return 2;
    return 0;
}
struct ReadOnly {
    int n;
    explicit operator const int&() { return n; }
};
int main() {
    Box<int> box{1, 3};
    ReadOnly view{2};
    if (&view.operator L<const int>() != &view.n) return 3;
#ifdef BAD_CONST
    view.operator L<int>() = 4;
#endif
#ifdef BAD_CATEGORY
    (void)view.operator R<const int>();
#endif
#ifdef BAD_TYPE
    (void)box.operator L<double>();
#endif
    return check(box);
}
