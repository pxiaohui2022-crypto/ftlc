// Compile with -std=c++26. Each BAD_* build must fail with the indicated reason.
#if !defined(__cpp_deleted_function) || __cpp_deleted_function < 202403L
#error missing C++26 deleted function feature macro
#endif

constexpr int value(const int& x) { return x; }
constexpr int value(int&&) = delete("use an " "lvalue");

struct Handle {
    Handle() = default;
    Handle(const Handle&) = delete("unique handle");
    void reset(int) = delete("use clear");
    friend void operator+(Handle, int) = delete("invalid arithmetic");
};

template<class T> void send(T) = delete("unsupported payload");
void send(int) {}

#if defined(BAD_ESCAPE)
void malformed() = delete("invalid " "\x41"); // numeric escape
#elif defined(BAD_PREFIX)
void malformed() = delete(u8"invalid"); // requires an ordinary string
#elif defined(BAD_EXPRESSION)
template<class T> void malformed(T) = delete(42); // requires a string literal
#endif

int main() {
    int n = 7;
    send(n);
#if defined(BAD_OVERLOAD)
    return value(7); // use an lvalue
#elif defined(BAD_MEMBER)
    Handle{}.reset(0); // use clear
#elif defined(BAD_FRIEND)
    Handle{} + 1; // invalid arithmetic
#elif defined(BAD_TEMPLATE)
    send(1.5); // unsupported payload
#elif defined(BAD_COPY)
    Handle h;
    Handle copy(h); // unique handle
#endif
    return value(n) != 7;
}
