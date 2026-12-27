// Compile and run as C++20. BAD_SCOPE must fail.
namespace left { int n; void inc() { ++n; } }
namespace right { int n; void inc() { ++n; } }

int main() {
    {
        namespace current = left;
        struct Outer {
            ~Outer() { current::inc(); }
        } outer;
        {
            namespace current = right;
            struct Inner {
                void run() { current::inc(); }
                ~Inner() { current::inc(); }
            } inner;
            inner.run();
        }
        if (left::n != 0 || right::n != 2) return 1;
    }
#ifdef BAD_SCOPE
    struct Later { void run() { current::inc(); } } later;
    later.run();
#endif
    return left::n != 1 || right::n != 2;
}
