// MIT License, see LICENSE

//@section *
// GNU C++11 string entry points. The native driver supplies the common
// Itanium prefix. The allocator and every heap operation belong to the host.
void __ftl_gs_C1Ev(void*) noexcept;
void __ftl_gs_C1EPKcRKS3_(void*, const char*, const void*);
void __ftl_gs_C1EPKcmRKS3_(void*, const char*, unsigned long, const void*);
void __ftl_gs_C1EmcRKS3_(void*, unsigned long, char, const void*);
void __ftl_gs_C1ERKS4_(void*, const void*);
void __ftl_gs_C1EOS4_(void*, void*) noexcept;
void __ftl_gs_D1Ev(void*) noexcept;
void* __ftl_gs_aSERKS4_(void*, const void*);
void* __ftl_gs_aSEOS4_(void*, void*) noexcept;
void* __ftl_gs_6assignEPKc(void*, const char*);
void* __ftl_gs_6assignEPKcm(void*, const char*, unsigned long);
void* __ftl_gs_6appendEPKc(void*, const char*);
void* __ftl_gs_6appendEPKcm(void*, const char*, unsigned long);
void __ftl_gs_9push_backEc(void*, char);
void __ftl_gs_6resizeEmc(void*, unsigned long, char);
void __ftl_gs_7reserveEm(void*, unsigned long);
void __ftl_gs_13shrink_to_fitEv(void*) noexcept;
void __ftl_gs_4swapERS4_(void*, void*) noexcept;

class string_view;
class __ftl_gnu_string {
  char* __p;
  unsigned long __n;
  union { char __local[16]; unsigned long __cap; };

 public:
  using value_type = char;
  using traits_type = char_traits<char>;
  using allocator_type = allocator<char>;
  using size_type = unsigned long;
  using iterator = char*;
  using const_iterator = const char*;
  static constexpr size_type npos = size_type(-1);
  __ftl_gnu_string() noexcept { __ftl_gs_C1Ev(this); }
  __ftl_gnu_string(decltype(nullptr)) = delete;
  __ftl_gnu_string(const char* s) { allocator_type a; __ftl_gs_C1EPKcRKS3_(this, s, &a); }
  __ftl_gnu_string(const char* s, size_type n) { allocator_type a; __ftl_gs_C1EPKcmRKS3_(this, s, n, &a); }
  explicit __ftl_gnu_string(const string_view& s) : __ftl_gnu_string(s.data(), s.size()) {}
  __ftl_gnu_string(size_type n, char c) { allocator_type a; __ftl_gs_C1EmcRKS3_(this, n, c, &a); }
  __ftl_gnu_string(const __ftl_gnu_string& s) { __ftl_gs_C1ERKS4_(this, &s); }
  __ftl_gnu_string(__ftl_gnu_string&& s) noexcept { __ftl_gs_C1EOS4_(this, &s); }
  ~__ftl_gnu_string() { __ftl_gs_D1Ev(this); }
  __ftl_gnu_string& operator=(const __ftl_gnu_string& s) { __ftl_gs_aSERKS4_(this, &s); return *this; }
  __ftl_gnu_string& operator=(__ftl_gnu_string&& s) noexcept { __ftl_gs_aSEOS4_(this, &s); return *this; }
  __ftl_gnu_string& operator=(const char* s) { return assign(s); }
  __ftl_gnu_string& operator=(const string_view& s) { return assign(s.data(), s.size()); }
  __ftl_gnu_string& operator=(decltype(nullptr)) = delete;
  __ftl_gnu_string& assign(const char* s) { __ftl_gs_6assignEPKc(this, s); return *this; }
  __ftl_gnu_string& assign(const char* s, size_type n) { __ftl_gs_6assignEPKcm(this, s, n); return *this; }
  __ftl_gnu_string& assign(const string_view& s) { return assign(s.data(), s.size()); }
  __ftl_gnu_string& append(const char* s) { __ftl_gs_6appendEPKc(this, s); return *this; }
  __ftl_gnu_string& append(const char* s, size_type n) { __ftl_gs_6appendEPKcm(this, s, n); return *this; }
  __ftl_gnu_string& append(const __ftl_gnu_string& s) { return append(s.data(), s.size()); }
  __ftl_gnu_string& append(const string_view& s) { return append(s.data(), s.size()); }
  __ftl_gnu_string& operator+=(const __ftl_gnu_string& s) { return append(s); }
  __ftl_gnu_string& operator+=(const char* s) { return append(s); }
  __ftl_gnu_string& operator+=(const string_view& s) { return append(s); }
  __ftl_gnu_string& operator+=(char c) { push_back(c); return *this; }
  void push_back(char c) { __ftl_gs_9push_backEc(this, c); }
  void resize(size_type n, char c = 0) { __ftl_gs_6resizeEmc(this, n, c); }
  void reserve(size_type n) { __ftl_gs_7reserveEm(this, n); }
  void shrink_to_fit() noexcept { __ftl_gs_13shrink_to_fitEv(this); }
  void swap(__ftl_gnu_string& s) noexcept { __ftl_gs_4swapERS4_(this, &s); }
  size_type size() const noexcept { return __n; }
  size_type length() const noexcept { return __n; }
  size_type capacity() const noexcept { return __p == __local ? 15 : __cap; }
  bool empty() const noexcept { return !__n; }
  void clear() noexcept { __p[0] = 0; __n = 0; }
  char* data() noexcept { return __p; }
  const char* data() const noexcept { return __p; }
  const char* c_str() const noexcept { return __p; }
  char& operator[](size_type i) noexcept { return __p[i]; }
  const char& operator[](size_type i) const noexcept { return __p[i]; }
  char* begin() noexcept { return __p; }
  const char* begin() const noexcept { return __p; }
  char* end() noexcept { return __p + __n; }
  const char* end() const noexcept { return __p + __n; }
};
