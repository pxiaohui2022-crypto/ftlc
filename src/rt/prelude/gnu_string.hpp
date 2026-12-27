// MIT License, see LICENSE

//@section *
// GNU C++11 string entry points. The native driver supplies the common
// Itanium prefix. The allocator and every heap operation belong to the host.
void __ftl_gs_C1Ev(void*) noexcept;
void __ftl_gs_C1EPKcRKS3_(void*, const char*, const void*);
void __ftl_gs_C1EPKcmRKS3_(void*, const char*, unsigned long, const void*);
void __ftl_gs_C1EmcRKS3_(void*, unsigned long, char, const void*);
void __ftl_gs_C1ERKS4_(void*, const void*);
void __ftl_gs_C1ERKS4_mm(void*, const void*, unsigned long, unsigned long);
void __ftl_gs_C1EOS4_(void*, void*) noexcept;
void __ftl_gs_D1Ev(void*) noexcept;
void* __ftl_gs_aSERKS4_(void*, const void*);
void* __ftl_gs_aSEOS4_(void*, void*) noexcept;
void* __ftl_gs_6assignEPKc(void*, const char*);
void* __ftl_gs_6assignEPKcm(void*, const char*, unsigned long);
void* __ftl_gs_6assignEmc(void*, unsigned long, char);
void* __ftl_gs_6appendEPKc(void*, const char*);
void* __ftl_gs_6appendEPKcm(void*, const char*, unsigned long);
void* __ftl_gs_6appendEmc(void*, unsigned long, char);
void* __ftl_gs_6appendERKS4_mm(void*, const void*, unsigned long, unsigned long);
char* __ftl_gs_2atEm(void*, unsigned long);
const char* __ftl_gs_K2atEm(const void*, unsigned long);
int __ftl_gs_K7compareERKS4_(const void*, const void*) noexcept;
int __ftl_gs_K7compareEPKc(const void*, const char*);
int __ftl_gs_K7compareEmmPKcm(const void*, unsigned long, unsigned long, const char*, unsigned long);
unsigned long __ftl_gs_K4findEPKcmm(const void*, const char*, unsigned long, unsigned long) noexcept;
unsigned long __ftl_gs_K4findEPKcm(const void*, const char*, unsigned long) noexcept;
unsigned long __ftl_gs_K4findEcm(const void*, char, unsigned long) noexcept;
unsigned long __ftl_gs_K5rfindEPKcmm(const void*, const char*, unsigned long, unsigned long) noexcept;
unsigned long __ftl_gs_K5rfindEPKcm(const void*, const char*, unsigned long) noexcept;
unsigned long __ftl_gs_K5rfindEcm(const void*, char, unsigned long) noexcept;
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
  __ftl_gnu_string(const __ftl_gnu_string& s, size_type pos, size_type n = npos) {
    __ftl_gs_C1ERKS4_mm(this, &s, pos, n);
  }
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
  __ftl_gnu_string& assign(const __ftl_gnu_string& s) { return *this = s; }
  __ftl_gnu_string& assign(size_type n, char c) { __ftl_gs_6assignEmc(this, n, c); return *this; }
  __ftl_gnu_string& append(const char* s) { __ftl_gs_6appendEPKc(this, s); return *this; }
  __ftl_gnu_string& append(const char* s, size_type n) { __ftl_gs_6appendEPKcm(this, s, n); return *this; }
  __ftl_gnu_string& append(const __ftl_gnu_string& s) { return append(s.data(), s.size()); }
  __ftl_gnu_string& append(const string_view& s) { return append(s.data(), s.size()); }
  __ftl_gnu_string& append(size_type n, char c) { __ftl_gs_6appendEmc(this, n, c); return *this; }
  __ftl_gnu_string& append(const __ftl_gnu_string& s, size_type pos, size_type n = npos) {
    __ftl_gs_6appendERKS4_mm(this, &s, pos, n);
    return *this;
  }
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
  char& at(size_type i) { return *__ftl_gs_2atEm(this, i); }
  const char& at(size_type i) const { return *__ftl_gs_K2atEm(this, i); }
  char& front() noexcept { return __p[0]; }
  const char& front() const noexcept { return __p[0]; }
  char& back() noexcept { return __p[__n - 1]; }
  const char& back() const noexcept { return __p[__n - 1]; }
  __ftl_gnu_string substr(size_type pos = 0, size_type n = npos) const {
    return __ftl_gnu_string(*this, pos, n);
  }
  int compare(const __ftl_gnu_string& s) const noexcept { return __ftl_gs_K7compareERKS4_(this, &s); }
  int compare(const char* p) const { return __ftl_gs_K7compareEPKc(this, p); }
  int compare(size_type pos, size_type n, const char* p, size_type k) const {
    return __ftl_gs_K7compareEmmPKcm(this, pos, n, p, k);
  }
  int compare(const string_view& s) const noexcept { return compare(0, npos, s.data(), s.size()); }
  bool starts_with(string_view s) const noexcept {
    return s.empty() || (s.size() <= __n && compare(0, s.size(), s.data(), s.size()) == 0);
  }
  bool starts_with(char c) const noexcept { return !empty() && front() == c; }
  bool starts_with(const char* p) const noexcept {
    for (size_type i = 0; p[i]; ++i)
      if (i == __n || __p[i] != p[i]) return false;
    return true;
  }
  bool ends_with(string_view s) const noexcept {
    return s.empty() || (s.size() <= __n && compare(__n - s.size(), s.size(), s.data(), s.size()) == 0);
  }
  bool ends_with(char c) const noexcept { return !empty() && back() == c; }
  bool ends_with(const char* p) const noexcept {
    size_type n = 0;
    while (n < __n && p[n]) ++n;
    return !p[n] && ends_with(string_view(p, n));
  }
  bool contains(string_view s) const noexcept { return s.empty() || find(s) != npos; }
  bool contains(char c) const noexcept { return find(c) != npos; }
  bool contains(const char* p) const noexcept { return find(p) != npos; }
  bool operator==(const __ftl_gnu_string& s) const noexcept { return compare(s) == 0; }
  bool operator==(const char* s) const { return compare(s) == 0; }
  bool operator==(const string_view& s) const noexcept { return compare(s) == 0; }
  bool operator!=(const __ftl_gnu_string& s) const noexcept { return compare(s) != 0; }
  bool operator!=(const char* s) const { return compare(s) != 0; }
  bool operator!=(const string_view& s) const noexcept { return compare(s) != 0; }
  auto operator<=>(const __ftl_gnu_string& s) const noexcept { return compare(s) <=> 0; }
  auto operator<=>(const char* s) const { return compare(s) <=> 0; }
  auto operator<=>(const string_view& s) const noexcept { return compare(s) <=> 0; }
  template <class = void> friend bool operator==(const string_view& v, const __ftl_gnu_string& s) { return s.compare(v) == 0; }
  template <class = void> friend bool operator!=(const string_view& v, const __ftl_gnu_string& s) { return s.compare(v) != 0; }
  template <class = void> friend bool operator<(const string_view& v, const __ftl_gnu_string& s) { return s.compare(v) > 0; }
  template <class = void> friend bool operator>(const string_view& v, const __ftl_gnu_string& s) { return s.compare(v) < 0; }
  template <class = void> friend bool operator<=(const string_view& v, const __ftl_gnu_string& s) { return s.compare(v) >= 0; }
  template <class = void> friend bool operator>=(const string_view& v, const __ftl_gnu_string& s) { return s.compare(v) <= 0; }
  size_type find(const char* p, size_type pos, size_type n) const noexcept {
    return __ftl_gs_K4findEPKcmm(this, p, pos, n);
  }
  size_type find(const char* p, size_type pos = 0) const noexcept { return __ftl_gs_K4findEPKcm(this, p, pos); }
  size_type find(char c, size_type pos = 0) const noexcept { return __ftl_gs_K4findEcm(this, c, pos); }
  size_type find(const __ftl_gnu_string& s, size_type pos = 0) const noexcept { return find(s.data(), pos, s.size()); }
  size_type find(const string_view& s, size_type pos = 0) const noexcept { return find(s.data(), pos, s.size()); }
  size_type rfind(const char* p, size_type pos, size_type n) const noexcept {
    return __ftl_gs_K5rfindEPKcmm(this, p, pos, n);
  }
  size_type rfind(const char* p, size_type pos = npos) const noexcept { return __ftl_gs_K5rfindEPKcm(this, p, pos); }
  size_type rfind(char c, size_type pos = npos) const noexcept { return __ftl_gs_K5rfindEcm(this, c, pos); }
  size_type rfind(const __ftl_gnu_string& s, size_type pos = npos) const noexcept { return rfind(s.data(), pos, s.size()); }
  size_type rfind(const string_view& s, size_type pos = npos) const noexcept { return rfind(s.data(), pos, s.size()); }
  __ftl_gnu_string operator+(const __ftl_gnu_string& s) const & { __ftl_gnu_string out(*this); out.append(s); return out; }
  __ftl_gnu_string operator+(const char* s) const & { __ftl_gnu_string out(*this); out.append(s); return out; }
  __ftl_gnu_string operator+(char c) const & { __ftl_gnu_string out(*this); out.push_back(c); return out; }
  __ftl_gnu_string operator+(const __ftl_gnu_string& s) && { return static_cast<__ftl_gnu_string&&>(append(s)); }
  __ftl_gnu_string operator+(const char* s) && { return static_cast<__ftl_gnu_string&&>(append(s)); }
  __ftl_gnu_string operator+(char c) && { push_back(c); return static_cast<__ftl_gnu_string&&>(*this); }
  template <class = void> friend __ftl_gnu_string operator+(const char* p, const __ftl_gnu_string& s) {
    __ftl_gnu_string out(p);
    out.append(s);
    return out;
  }
  template <class = void> friend __ftl_gnu_string operator+(char c, const __ftl_gnu_string& s) {
    __ftl_gnu_string out(1, c);
    out.append(s);
    return out;
  }
  char* begin() noexcept { return __p; }
  const char* begin() const noexcept { return __p; }
  char* end() noexcept { return __p + __n; }
  const char* end() const noexcept { return __p + __n; }
};

template <class T> __ftl_gnu_string __ftl_gnu_decimal(T value) {
  // Form the magnitude in unsigned arithmetic so the signed minimum fits.
  bool negative = value < 0;
  unsigned long magnitude = static_cast<unsigned long>(value);
  if (negative) magnitude = 0UL - magnitude;
  char digits[21];
  char* end = digits + sizeof(digits);
  char* p = end;
  do {
    *--p = char('0' + magnitude % 10);
    magnitude /= 10;
  } while (magnitude);
  if (negative) *--p = '-';
  return __ftl_gnu_string(p, end - p);
}
