// MIT License, see LICENSE

//@section @gnu-vector
void* __ftl_gnu_vec_new(unsigned long);
void __ftl_gnu_vec_delete(void*) noexcept;
[[noreturn]] void __ftl_gnu_vec_length(const char*);
[[noreturn]] void __ftl_gnu_vec_range(const char*);

// Native libstdc++ objects own three pointers. Only arithmetic elements
// using the default allocator are admitted by the frontend.
template <class T> class __ftl_gnu_vector {
  T* __b = nullptr;
  T* __e = nullptr;
  T* __c = nullptr;

  void __release() noexcept {
    if (__b) __ftl_gnu_vec_delete(__b);
    __b = __e = __c = nullptr;
  }
  void __take(__ftl_gnu_vector& other) noexcept {
    __b = other.__b;
    __e = other.__e;
    __c = other.__c;
    other.__b = other.__e = other.__c = nullptr;
  }
  void __grow(unsigned long n) {
    if (n > max_size() - size()) __ftl_gnu_vec_length("vector growth exceeds max_size()");
    if (size() + n > capacity()) {
      unsigned long more = size() > n ? size() : n;
      reserve(more > max_size() - size() ? max_size() : size() + more);
    }
  }
  void __copy(const T* p, unsigned long n) {
    reserve(n);
    for (unsigned long i = 0; i < n; ++i) __b[i] = p[i];
    __e = n ? __b + n : __b;
  }
  T* __gap(unsigned long at, unsigned long n) {
    if (!n) return __b ? __b + at : __b;
    __grow(n);
    for (unsigned long i = size(); i > at; --i) __b[i+n-1] = __b[i-1];
    __e += n;
    return __b + at;
  }
public:
  using value_type = T;
  using allocator_type = allocator<T>;
  using size_type = unsigned long;
  using difference_type = long;
  using pointer = T*;
  using const_pointer = const T*;
  using reference = T&;
  using const_reference = const T&;
  using iterator = T*;
  using const_iterator = const T*;

  __ftl_gnu_vector() noexcept {}
  explicit __ftl_gnu_vector(size_type n) { resize(n); }
  __ftl_gnu_vector(size_type n, const T& value) { resize(n, value); }
  template <class I> requires (is_same_v<I, T*> || is_same_v<I, const T*>)
  __ftl_gnu_vector(I first, I last) { __copy(first, first == last ? 0 : (size_type)(last-first)); }
  template <class I> requires (!is_same_v<I, T*> && !is_same_v<I, const T*> && requires(I i) { *i; ++i; i != i; })
  __ftl_gnu_vector(I first, I last) {
    // An input iterator can be single-pass. Let a complete object own the
    // allocation until all iterator operations and conversions succeed.
    __ftl_gnu_vector tmp;
    for (; first != last; ++first) tmp.push_back(*first);
    __take(tmp);
  }
  __ftl_gnu_vector(initializer_list<T> init) { __copy(init.begin(), init.size()); }
  __ftl_gnu_vector(const __ftl_gnu_vector& o) { __copy(o.data(), o.size()); }
  __ftl_gnu_vector(__ftl_gnu_vector&& o) noexcept { __take(o); }
  ~__ftl_gnu_vector() noexcept { __release(); }
  __ftl_gnu_vector& operator=(const __ftl_gnu_vector& o) {
    if (this != &o) __copy(o.data(), o.size());
    return *this;
  }
  __ftl_gnu_vector& operator=(__ftl_gnu_vector&& o) noexcept {
    if (this != &o) { __release(); __take(o); }
    return *this;
  }
  __ftl_gnu_vector& operator=(initializer_list<T> init) {
    __copy(init.begin(), init.size());
    return *this;
  }
  void swap(__ftl_gnu_vector& other) noexcept {
    T* b = __b;
    T* e = __e;
    T* c = __c;
    __b = other.__b;
    __e = other.__e;
    __c = other.__c;
    other.__b = b;
    other.__e = e;
    other.__c = c;
  }
  // Take a scalar copy before reserve so the value can alias an element.
  void assign(size_type n, T value) {
    reserve(n);
    for (size_type i = 0; i < n; ++i) __b[i] = value;
    __e = n ? __b + n : __b;
  }
  template <class I> requires (is_same_v<I, T*> || is_same_v<I, const T*>)
  void assign(I first, I last) { __copy(first, first == last ? 0 : (size_type)(last-first)); }
  template <class I> requires (!is_same_v<I, T*> && !is_same_v<I, const T*> && requires(I i) { *i; ++i; i != i; })
  void assign(I first, I last) {
    __ftl_gnu_vector tmp(first, last);
    swap(tmp);
  }
  void assign(initializer_list<T> init) { __copy(init.begin(), init.size()); }
  size_type size() const noexcept { return __b ? (size_type)(__e - __b) : 0; }
  size_type capacity() const noexcept { return __b ? (size_type)(__c - __b) : 0; }
  size_type max_size() const noexcept { return (~0ul >> 1) / sizeof(T); }
  bool empty() const noexcept { return __b == __e; }
  T* data() noexcept { return __b; }
  const T* data() const noexcept { return __b; }
  T* begin() noexcept { return __b; }
  T* end() noexcept { return __e; }
  const T* begin() const noexcept { return __b; }
  const T* end() const noexcept { return __e; }
  const T* cbegin() const noexcept { return __b; }
  const T* cend() const noexcept { return __e; }
  T& operator[](size_type i) noexcept { return __b[i]; }
  const T& operator[](size_type i) const noexcept { return __b[i]; }
  bool operator==(const __ftl_gnu_vector& other) const {
    if (size() != other.size()) return false;
    for (size_type i=0; i<size(); ++i)
      if (!(__b[i] == other.__b[i])) return false;
    return true;
  }
  bool operator!=(const __ftl_gnu_vector& other) const { return !(*this == other); }
  T& at(size_type i) {
    if (i >= size()) __ftl_gnu_vec_range("vector::at");
    return __b[i];
  }
  const T& at(size_type i) const {
    if (i >= size()) __ftl_gnu_vec_range("vector::at");
    return __b[i];
  }
  T& front() noexcept { return *__b; }
  const T& front() const noexcept { return *__b; }
  T& back() noexcept { return __e[-1]; }
  const T& back() const noexcept { return __e[-1]; }
  void reserve(size_type n) {
    if (n <= capacity()) return;
    if (n > max_size()) __ftl_gnu_vec_length("vector::reserve");
    T* p = (T*)__ftl_gnu_vec_new(n * sizeof(T));
    size_type used = size();
    for (size_type i = 0; i < used; ++i) p[i] = __b[i];
    __release();
    __b = p;
    __e = p + used;
    __c = p + n;
  }
  void resize(size_type n, T value = T()) {
    if (n > size()) {
      __grow(n - size());
      while (size() < n) *__e++ = value;
    } else __e = n ? __b + n : __b;
  }
  void push_back(T x) { __grow(1); *__e++ = x; }
  T& emplace_back(T x = T()) { push_back(x); return back(); }
  void pop_back() { --__e; }
  void clear() noexcept { __e = __b; }
  // The shrink request is non-binding. Empty buffers can always be released.
  void shrink_to_fit() noexcept { if (empty()) __release(); }
  template <class I> requires (is_same_v<I, T*> || is_same_v<I, const T*>)
  T* insert(const T* pos, I first, I last) {
    size_type n = first == last ? 0 : (size_type)(last-first);
    size_type at = __b ? (size_type)(pos-__b) : 0;
    bool local = n && __b && first >= __b && last <= __e;
    size_type start = local ? (size_type)(first-__b) : 0;
    T* p = __gap(at, n);
    for (size_type i = 0; i < n; ++i)
      p[i] = local ? __b[start+i+(start+i >= at ? n : 0)] : first[i];
    return p;
  }
  template <class I> requires (!is_same_v<I, T*> && !is_same_v<I, const T*> && requires(I i) { *i; ++i; i != i; })
  T* insert(const T* pos, I first, I last) {
    __ftl_gnu_vector tmp(first, last);
    return insert(pos, tmp.begin(), tmp.end());
  }
  T* insert(const T* pos, size_type n, T value) {
    T* p = __gap(__b ? (size_type)(pos-__b) : 0, n);
    for (size_type i = 0; i < n; ++i) p[i] = value;
    return p;
  }
  T* insert(const T* pos, initializer_list<T> init) { return insert(pos, init.begin(), init.end()); }
  T* insert(const T* pos, T value) { return insert(pos, 1, value); }
  T* emplace(const T* pos, T value = T()) { return insert(pos, value); }
  T* erase(const T* first, const T* last) {
    T* p = (T*)first;
    if (first == last) return p;
    T* q = p;
    while (last != __e) *q++ = *last++;
    __e = q;
    return p;
  }
  T* erase(const T* pos) { return erase(pos, pos+1); }
};
