# Command line

```sh
ftlc [options] <file.c|file.cpp|file.o>...
ftlc run [options] <file> [args]...      # several files: ftlc run <files>... -- [args]...
ftlc upgrade [<version>] [--check] [--force]
ftlc help [<topic>]
```

Options follow GCC's spelling, so most build systems work with `CC=ftlc CXX=ftlc`. `ftlc help all` lists the main
ones.

## Output

```sh
ftlc -o app main.c util.c   # a static executable (default name: a.out)
ftlc -c util.c              # an object, for a later ftlc link only
ftlc -S main.c              # writes main.s, an assembly listing for reading (needs objdump)
ftlc -E main.c              # preprocess only
ftlc -MD -MF dep.d main.c   # make dependencies (also -MMD -MT -MP)
```

`-lm`, `-lpthread`, `-lstdc++` need nothing; any other library: add its sources.

An object file (`-c`) and an archive of them hold the source text, absolute paths and the `-D` definitions:
treat them as source; only `ftlc` can link them. To share a program without its source, ship the linked executable.

## Speed

```sh
ftlc main.c                 # optimized: -O3 is the default
ftlc -O0 main.c             # no optimization; -g alone also picks -O0
ftlc -Os main.c             # smaller code
ftlc -j 8 main.c            # threads (default: one per core)
ftlc --cache main.c         # reuse unchanged compiles (FTLC_CACHE=1: always)
ftlc --pgo-train='{exe} input.txt' main.c   # profile-guided, in one step
ftlc --diff-opt main.c      # run at -O0 and -O3 and compare the output
ftlc --facts=facts.json main.c   # what the optimizer did, as JSON
```

`-g` adds debug information. On x86-64 Linux at `-O0`, gdb stops at a function or a `file:line`, `bt` shows
names and lines, and locals, arguments and class members print; library types such as `std::string` show their
raw fields.

`--facts=<file>` writes one JSON object, `{"ftlc_facts": 1, "opt": 3, "functions": [...]}`, with an entry for
each function in the program: its `name`, where it is defined (`at`, as `file:line`), its size before and after
optimization (`ir_before`, `ir_after`) and in machine code (`code_bytes`), the calls it inlined (`inlined`), the
calls left and why each was not inlined (`calls`, e.g. `"callee too large (76 > 60 IR instructions)"`), its loops
and whether each was vectorized, or why not (`loops`), and whether it may throw, allocate or make a system call
(`may_throw`, `allocates`, `syscall`: `null`, or the call or instruction that does). `runtime` is `true` for the
standard library's own functions. The program is the same as without `--facts`. The file is written at the link:
with `-c` there is nothing to write.

## Experimental native objects on x86-64 Linux

`--native-object` compiles a single C or C++ source to a relocatable ELF object for a host linker.
Use C linkage for exported functions and for imports from other objects. For example:

```sh
echo 'extern "C" double twice(double x) { return x * 2; }' > kernel.cpp
ftlc --native-object -O3 kernel.cpp -o kernel.o
cc -shared -Wl,-z,defs,-z,text kernel.o -o libkernel.so
```

Alternatively, place `--native-link` first to compile each C ABI source with FTLC and
invoke the system `cc` driver for startup files and linking. This mode accepts a simple
`int main()` or `int main(int, char**)` with the same runtime restrictions as the kernels.
Use a native object built with `--native-object` or `--native-link -c`, never an ordinary
FTLC source wrapper. Link inputs retain their order. With C++ sources, or
`-fnative-cxx` or `-fmodules` for a link of existing objects, the driver
adds the host libstdc++ and libm after the inputs.

```sh
ftlc --native-link -shared -O3 kernel.cpp -Wl,-z,defs -o libkernel.so
echo 'extern "C" double twice(double); int main() { return twice(21.) != 42.; }' > check.cpp
ftlc --native-link check.cpp -L. -lkernel -Wl,-rpath,'$ORIGIN' -o check
./check
```

This mode also accepts prebuilt libraries via `-L`, `-l`, .a or .so paths and linker
options via `-Wl,` or `-Xlinker`. Supply an ABI-compatible toolchain on PATH.
The kernels can make direct calls to C functions in prebuilt libraries. Supply any required headers with `-I`.
Run `sh tests/native_object.sh ./build/stage1` for shared library and archive examples.
For C linkage in a C++ namespace, use matching `extern "C"` declarations in
each translation unit. The ELF symbol has no namespace prefix. In a named
module, repeat the linkage specification on definitions so they remain
attached to the global module. See `CXX=g++-16 sh tests/native_c_linkage.sh ./ftlc`.

Fixed-arity functions can pass and return integers up to 64 bits, float,
double, data pointers and naturally aligned trivial structs. Void returns
are also supported. A struct may contain these scalar types, fixed-size
arrays and other supported structs. The SysV ABI places small structs in
integer and/or vector registers when the entire argument fits. Larger
structs and spilled arguments use the stack. Results larger than 16 bytes
use caller-provided storage. Unions, bit-fields, packed layouts, reference
fields, empty structs and alignment above 8 bytes are unsupported.
Run `sh tests/native_aggregates.sh ./ftlc` for C and C++ examples.
Function pointers with supported scalar signatures use native addresses, including
in static callback tables. Run `sh tests/native_callback.sh ./build/stage1` for examples.
On x86-64 Linux, member function pointers for non-polymorphic classes with
supported scalar signatures use the Itanium pair of function address and
signed `this` adjustment. They can cross ordinary object and module boundaries
by value, including conversions through non-virtual bases. Supported classes
under `-fnative-cxx` also use this pair for virtual calls, with a tagged byte
offset into the vtable. Other polymorphic classes and unsupported signatures
use a local dispatch table.
Keep those values and their storage within one translation unit.
Run `CXX=g++-16 sh tests/native_pmf_abi.sh ./ftlc` for mixed-object examples
and `CXX=g++-16 sh tests/native_member_pointer.sh ./ftlc` for local dispatch.
Native allocation calls use the host C heap. Match allocation and release
families in both directions. Only the C++ library layouts described below
are supported. FTLC function IDs must stay private. Ordinary static storage with constant initializers,
zero-initialized arrays and data pointers is supported. Public data symbols use the GOT for
inter-object reads and writes. Use matching layouts and declarations in all translation units.
Avoid weak definitions, aliases and mutable inline variables.
Run `sh tests/native_data.sh ./build/stage1` for C and C++ examples.

Ordinary namespace-scope objects can use dynamic initializers and destructors.
The host runs each translation unit's ELF `.init_array` entry at program startup
or shared library load. Destructors register with the host's `atexit` on successful
construction and run in reverse order on normal termination or glibc library unload.
Initializers and destructors must use supported native calls. GNU constructor
and destructor attributes, custom priorities and dynamic initialization of
global-module inline variables, global-module static data members and variable templates are unsupported.
Run `sh tests/native_init.sh ./build/stage1` for examples.

Native objects support C `_Thread_local` and C++ `thread_local` variables with zero or
constant initializers that need no address relocations. The x86-64 Linux backend
uses ELF general-dynamic TLS so shared libraries can also be loaded with `dlopen`.
Use matching declarations in every translation unit. C++ namespace-scope
objects can use dynamic initialization when the compiler can verify that
initialization does not throw. The GNU `_ZTH` symbols for a translation unit
share one guarded function. Imported variables use the equivalent of an
inlined `_ZTW` wrapper, checking for an optional initializer before TLS access.
`extern constinit thread_local int counter;` (C++20 or later) omits this check.
Objects with nontrivial destructors still need per-thread registration.
Function-local TLS initialization retries after an exception. Namespace-scope
inline TLS shares a GNU unique guard and exports a weak initialization alias.
Non-template classes can also declare ordinary and inline static TLS members.
Named modules support TLS variable templates and static TLS members of
class templates. TLS references and global-module TLS variable templates
are unsupported.
Run `sh tests/native_tls.sh ./build/stage1`,
`CXX=g++-16 sh tests/native_dynamic_tls.sh ./build/stage1` and
`CXX=g++-16 sh tests/native_tls_odr.sh ./build/stage1` for examples.

On glibc, function-local `thread_local` objects in supported non-template C++
inline functions share one instance per thread across translation units and
shared libraries. Their initialization guards and storage use Itanium names,
ELF COMDAT groups and GNU unique binding. Destructors run at thread exit
through `__cxa_thread_atexit_impl`. All definitions must use the same layout.
FTLC's private container layouts, throwing initialization and C-linkage inline
functions are outside this subset. See `sh tests/native_inline_tls.sh ./ftlc`.

Switches can use relative jump tables in position-independent code.
Unsupported relocations, including absolute jump tables, fail
at emission. This mode has no startup CPU check, so choose a compatible target ISA.
Ordinary `-c` retains the original FTLC unit format. Link native objects with the host toolchain.

### Experimental C++ functions

On Linux x86-64, add `-fnative-cxx` after the native mode option to import
and export ordinary non-inline free functions with Itanium C++ linkage.
Names can include namespaces and overloads. Signatures can use built-in
integers up to 64 bits, float, double, void, named enumerations and single-level
pointers or references to those scalar types. Enum names include the declaring
namespace, class and named module as applicable. Local and anonymous enums are
unsupported. Keep the same declarations in both
translation units and use the host C++ driver when linking its runtime.

Non-inline out-of-class definitions of methods also work for named classes
with naturally aligned scalar or supported aggregate fields. This includes
nested classes, non-virtual base classes, static, const and ref-qualified
methods, member operators and scalar conversion functions. See the module
subset below for virtual functions. Virtual bases remain unsupported.
The caller owns the object and passes its address as the implicit `this`
argument to non-static methods. Pointers and references to such classes
can be parameters or return values. Non-inline constructors (including copy
and move) and destructors, including out-of-class `= default` definitions,
use the Itanium complete-object symbols C1/D1.
Definitions also export the equivalent base-object symbols C2/D2.
Run `CXX=g++-16 sh tests/native_module_inheritance.sh ./ftlc` to compare
the symbols and base-subobject lifetimes in mixed module builds. Classes
with user-defined destructors must not cross this boundary by value. Bit-fields,
custom packing, over-aligned layouts and `abi_tag` attributes are outside
this subset.

```sh
ftlc --native-link -fnative-cxx -O3 -c math.cpp -o math.o
g++ -O3 main.cpp math.o -o run
sh tests/native_cxx.sh ./ftlc
sh tests/native_enums.sh ./ftlc
sh tests/native_members.sh ./ftlc
sh tests/native_aggregate_methods.sh ./ftlc
sh tests/native_owned_methods.sh ./ftlc
sh tests/native_lifetime.sh ./ftlc
sh tests/native_stdarray.sh ./ftlc
sh tests/native_span.sh ./ftlc
```

On x86-64 Linux, `-fgnu-string-abi` selects an experimental native
`std::string` subset for the libstdc++ C++11 ABI. Use the same mode in
all FTLC translation units and module interfaces sharing these types.
The host must use `_GLIBCXX_USE_CXX11_ABI=1`. The native linker adds
`-lstdc++`, or link the resulting objects with the host C++ driver.

```sh
ftlc --native-link -fnative-cxx -fgnu-string-abi -O3 -c text.cpp -o text.o
g++ main.cpp text.o -o run
sh tests/native_gnu_string.sh ./ftlc
sh tests/native_gnu_string_value.sh ./ftlc
sh tests/native_gnu_string_view.sh ./ftlc
sh tests/native_gnu_string_ops.sh ./ftlc
```

The supported type uses `char`, `std::char_traits<char>` and
`std::allocator<char>`. It stores a data pointer, a length and a union
of the 16-byte local buffer and allocated capacity. Construction,
copying, moving, growth and destruction call libstdc++. The subset
includes data access, indexing, size, capacity, reserve, resize, assign,
append, push_back, clear, swap and shrink_to_fit. Construction and
assignment from a string view preserve its full byte count. Comparisons,
concatenation, find, rfind, substr, at, starts_with, ends_with, contains
and integer `std::to_string` are also available. Bounds errors use
libstdc++ exceptions. C++ functions may
exchange pointers and references to strings and simple records containing
strings. C++ functions and methods can also pass and return strings by value,
including naturally aligned records of strings, supported vectors and arithmetic
fields with implicit copy, move and destruction. The caller constructs
and destroys the argument temporary and supplies storage for the result.
Other string specializations are outside this interface. The standalone runtime
retains its own ABI.

Use `-fnative-cxx -fgnu-vector-abi` to exchange libstdc++ vectors of
supported arithmetic types on this target. The layout has three pointers
and uses the host allocation functions. Supported operations include
copy and move, indexing, checked access, growth, insert, erase, assign and
swap. Range construction, assign and insert accept pointer pairs and
single-pass input iterators with values convertible to the element type.
Avoid `vector<bool>`, nested vectors, custom allocators,
debug iterators and types with non-trivial elements at this boundary.
Compile all providers and consumers with matching ABI options.

```sh
ftlc --native-link -fnative-cxx -fgnu-string-abi -fgnu-vector-abi -O3 -c data.cpp -o data.o
g++ -std=c++23 main.cpp data.o -o run
sh tests/native_cxx_link.sh ./ftlc
sh tests/native_vector_ranges.sh ./ftlc
```

Free functions can pass and return the same trivial structs by value.
Classes with non-trivial or deleted copy/move constructors, explicit
destructors, base classes or virtual methods are outside this subset.
Free functions can also pass and return `std::array<T, N>` by value,
pointer or reference when `N > 0` and `T` is a supported arithmetic type
or another such array. The native interface checks the contiguous `T[N]`
layout. User-defined class templates named `array` do not qualify.
Dynamic-extent `std::span<T>` of supported arithmetic types (including
`const T`) uses the x86-64 libstdc++ pointer-then-count layout. Keep the
backing storage alive while a caller or callee uses the span. Fixed extents
and other span layouts are outside this subset.
Keep other templates, data member pointers, variadic definitions and host
polymorphic objects off this boundary. This is a subset of the Itanium ABI.

Native x86-64 Linux callers support direct calls to external C variadic
functions with scalar arguments. The compiler converts the named parameters
and applies default promotions to the remaining arguments, including
`float` to `double`. It passes the count of vector argument registers
in `%al`. This includes host `printf`, `sprintf` and `snprintf`. Variadic
definitions, passing a `va_list` across the boundary, indirect calls to
variadic functions and aggregate variadic arguments remain unsupported.
See `tests/native_variadic.sh`.

In native C++ mode, supported dynamically initialized function statics
use the host C++ guard routines. Non-template inline C++ functions can
share their local objects and guards across translation units. Construction
failure aborts the guard for retry. A successfully constructed object with
a nontrivial destructor registers it with the host for exit or DSO unload.
See `tests/native_static_guard.sh` and `tests/native_inline_tls.sh`.

### Experimental native exception handling

Linux x86-64 native objects use the GNU unwinder. A single handler can
catch supported scalar types, standard exception references or `...`.
Rethrow with `throw;`. A caught standard exception is opaque and supports
direct `what()` calls. Direct throws support fundamental types and selected
`<stdexcept>` types constructed from narrow literals, character pointers or
supported GNU string expressions with `-fgnu-string-abi`. The latter require
the x86-64 libstdc++ C++11 string ABI. See `tests/native_std_message.sh`.
Use `tests/native_exception.sh`, `tests/native_std_catch.sh`,
`tests/native_container_unwind.sh` and `tests/native_partial_construction.sh`
to check mixed-language unwind and destruction.

Avoid nested try blocks, handler lists, function try blocks, user-defined
exception types in typed handlers and aggregate results at calls needing
an unwind edge. A `noexcept` function with a handler requires `catch (...)`.
Do not allow exceptions to escape an OpenMP worker, a contract predicate
or an initializer with no supported cleanup path.
An unhandled exception from a precompiled function, a function pointer
or a virtual call invokes `std::terminate` at the OpenMP worker boundary.
This applies even to C-linkage callbacks. If linking such objects with
a C driver outside FTLC, add `-lstdc++` for the GNU exception personality.
The compiler still rejects explicit unhandled throws inside the region.
Run `CXX=g++-16 sh tests/native_omp_virtual.sh ./ftlc` and
`CXX=g++-16 sh tests/native_nothrow.sh ./ftlc` to check the boundaries.

### Native C++26 contracts

Use `--native-link -std=c++26` or `--native-link -fcontracts` with
nonthrowing predicates and the default violation handler. Native objects
support ignore, observe, enforce and quick_enforce. Terminating checks call
the host's `std::terminate`. Link prebuilt contract objects with the host C++
driver or supply `-lstdc++`. Custom contract violation handlers and predicates
requiring exception handling are unsupported.

### Experimental C and C++ OpenMP subset

On x86-64 Linux, `-fopenmp` selects native objects, with the native C++ ABI
for C++ sources. For example, compile and link in one command or two steps.

```sh
ftlc -O3 -fopenmp main.cpp kernel.cpp -o app
ftlc -O3 -fopenmp -c main.cpp kernel.cpp
ftlc -fopenmp main.o kernel.o -o app
```

FTLC compiles each source. The system `cc` links the objects with libgomp
and `-pthread`. Use exactly one GOMP-compatible runtime. Explicit `-lomp` or
`-liomp5` selects that runtime instead. For an alternative runtime, supply
its matching header with `-I` or `-isystem`. If the requested `omp.h` is absent
from user include paths, FTLC queries the host compiler for its location.
This keeps the runtime's actual lock layout, declarations and calling convention.
C sources keep C name lookup, conversions and type rules. The C frontend shares
the parallel, worksharing and SIMD loop lowering with C++. The current C subset
supports integer and pointer loops, affine non-rectangular nests, scalar
reductions, firstprivate and lastprivate, sections, single, critical, ordered,
master and barriers. Task and taskloop use native libgomp packets, including
dependencies, task reductions and detach events. Use fixed-size, trivially
copyable task captures. See `tests/native_omp_c.sh` and `tests/native_omp_c_tasks.sh`
for mixed GCC links, CMake, data sharing and host OpenMP runtime checks.

Native C variable-length arrays use the host heap and release storage on scope
exit. Explicit parallel private, firstprivate and lastprivate arrays retain
the declaring scope's evaluated extents. Variable-size task packets and
implicit private VLA captures are unsupported. A nonpositive extent, size
overflow or failed allocation terminates the process. See `tests/native_omp_vla.sh`.

The explicit `--native-link` and `--native-object` modes still work in either
option order. Pass `-fnative-cxx` with those explicit modes for C++ exports.
`-fno-openmp` disables parallel directives and automatic runtime linking.
The last of `-fopenmp` and `-fno-openmp` takes precedence. In isolation
`-fopenmp-simd` enables only the SIMD constituent and adds no OpenMP runtime.

`-fopenmp` defines `__FTLC_OPENMP_SUBSET__=1`, `_REENTRANT=1` and, by default,
`_OPENMP=200203` for conditional compilation. This conservative compatibility
value does not certify full support for the corresponding specification.
Use `-fopenmp-version=199810` for older feature guards or
`-fopenmp-version=0` to leave `_OPENMP` undefined. Use `-E -dM` to inspect
these macros. Both `#pragma omp` and `_Pragma("omp ...")` expand clause macros.
C++ also accepts `[[omp::directive(...)]]` for supported directives and
`[[omp::sequence(...)]]` for a parallel region containing a worksharing loop.
See `tests/native_omp_driver.sh` for split linking, CMake detection, common
runtime queries and synchronization through ordinary and nested locks.

```cpp
int main() {
    int sum = 0;
    #pragma omp parallel for num_threads(2) schedule(static) reduction(+:sum)
    for (int i = 0; i < 100; ++i) { sum += i; }
    return sum != 4950;
}
```

The supported forms are braced parallel blocks and parallel for loops with a
declared int or named integral index up to 64 bits, literal or variable bounds
representable by the index type, < or <=, and a supported positive increment.
Expression bounds, simple member upper bounds (including zero-argument accessors) and single assignment
loop bodies are also accepted. Use `collapse(2)` with two directly nested
rectangular loops using distinct indices. Their combined trip count must
fit in an unsigned 64-bit integer. Use static, static with chunk size 1, or dynamic
with an optional positive integer chunk size. Dynamic scheduling uses disjoint
ranges of chunks with work stealing for teams of 2 to 32 workers and at least
one chunk per worker pair. Larger teams and short loops share a single counter.
A team of one runs the loop directly. Clauses include if, num_threads (a positive
integer or variable), and scalar reductions using +, |, min or max. Other variables
are shared by reference.
At the top level of a parallel block, for (static or static,1), single (executed
by thread zero) and barrier are supported. Both worksharing constructs include
an implicit barrier. Unnamed critical sections, structured conditionals and
returns local to lambda bodies are covered by `tests/native_omp_control.sh`.
Other nested directives, nowait, offload, escaping exceptions and
nonlocal jumps are outside this subset. Use only well-formed structured blocks.
There is no OpenMP conformance claim. A direct printf call with supported scalar
arguments can use the host libc. Other variadic and FTLC runtime calls remain restricted.
Run `sh tests/native_openmp.sh ./linkcc` for an executable comparison with GCC.

In native mode, link with `-lm` for host scalar math calls. The supported
signatures use all float or all double arguments and a result of the same
type. See `tests/native_math.sh` for examples and special-value checks.

## Named module dependency scans

`ftlc -std=c++26 -E -fmodules -fdeps-format=p1689r5 -fdeps-file=unit.json -fdeps-target=unit.o unit.cppm -o unit.ii`
reports module interfaces, partitions and imports from the preprocessed input.
Use one input per scan. Named module providers need not exist yet. Build
imported header units first because their macros can select named imports
inside conditional directives. Scans never publish module interfaces.

## Compiling named modules

On x86-64 Linux, `-fmodules` without `-E` uses native C++ objects. Build
the provider first. Run each command in the same working directory.

```sh
printf '%s\n' 'export module math;' 'export int twice(int n) { return 2*n; }' >math.cppm
printf '%s\n' 'import math;' 'int main() { return twice(21) != 42; }' >main.cpp
ftlc -std=c++26 -fmodules -c math.cppm -o math.o
ftlc -std=c++26 -fmodules -c main.cpp -o main.o
ftlc -std=c++26 -fmodules math.o main.o -o main
./main
```

The provider writes `.ftlc-modules/math.fmi` and a relocatable ELF object.
The interface contains preprocessed declarations and retained inline and
template bodies. It does not import the provider's macros. Each compiler
uses its own interface format. To link FTLC and GCC objects, compile the
interface separately with each compiler, and link one provider object.

Use `-fmodules-cache-path=DIR` for a separate directory per build configuration,
`-fmodule-output=FILE` for a provider and `-fmodule-file=NAME=FILE` for a consumer.
Use matching language, reflection, contract and target settings. Rebuild
dependents after a change to an imported interface. An explicit `-MD -MF`
dependency file lists the interfaces read during compilation.

The experimental subset includes primary interfaces, partitions, implementation
units and re-exports. It merges visible namespace overloads and preserves
global fragment ownership when replaying imported declarations.
Each interface and partition owns a GCC-compatible `_ZGI` initializer. It
initializes imported units before its own namespace-scope objects, at most
once per loaded definition. Non-partition implementation units implicitly
import the primary interface. Link the object for every dependency, including
those imported only for initialization. Run
`CXX=g++-16 sh tests/native_module_init.sh ./ftlc` to check mixed objects,
initialization and shared library unload. Named-module inline variables use
GNU unique COMDAT storage and dynamic guards. Each object's data and address
relocations belong to one group. Run
`CXX=g++-16 sh tests/native_module_reloc.sh ./ftlc` for pointer, reference
and callback examples. Incompatible container layouts remain unsupported. Imported
ordinary function definitions retain their definition status for diagnostics
without exposing their bodies. Run
`CXX=g++-16 sh tests/native_module_ownership.sh ./ftlc` for examples.
Named-module non-template classes can define static data members inline or
in a separate unit of the same module. The owning class supplies the module
component of the ELF name. Run
`CXX=g++-16 sh tests/native_module_statics.sh ./ftlc` for mixed definitions.
Variable templates and static members of class templates with type and
integral arguments can be instantiated in both the interface and its
importers. Each specialization shares storage and one initialization guard.
Run `CXX=g++-16 sh tests/native_module_templates.sh ./ftlc` to check both
link orders, including a specialization used only in the importer.
For thread-local instances, storage and initialization guards are shared
per thread. Run `CXX=g++-16 sh tests/native_module_template_tls.sh ./ftlc`
for concurrent access, identity and teardown through re-exported partitions.
Explicit instantiations of supported functions, variables and simple classes
can be defined in a module implementation unit. An `extern template`
declaration keeps the corresponding native definitions in that object,
including the class's defined static members and non-template methods.
Run `CXX=g++-16 sh tests/native_module_instances.sh ./ftlc` to check
weak entry points, initialization ownership and mixed object files.
With `-fnative-cxx` or named modules, classes with scalar virtual methods
can share an Itanium vtable and RTTI with GNU objects. This covers a root
class or a single
public primary base, ordinary overrides, virtual member pointers,
`dynamic_cast` within the hierarchy and local `typeid` comparisons.
Keep the runtime library's `std::type_info` objects private. The table
includes pure virtual slots and both complete and deleting destructor
entries. Virtual bases, multiple polymorphic bases, class-specific delete,
qualified global delete on polymorphic objects and potentially throwing
virtual destructors are outside this subset.
Run `CXX=g++-16 sh tests/native_module_vtable.sh ./ftlc` for linkage tests.
Run `CXX=g++-16 sh tests/native_virtual_dtor.sh ./ftlc` for mixed-object
destruction through base pointers.
An individual static data member, constructor, destructor or ordinary method
can also be instantiated separately. For address-taken module functions and
static methods with native callback signatures, importers resolve the same
weak symbol. Run `CXX=g++-16 sh tests/native_module_member_instances.sh ./ftlc`
to check function identity, non-inline TLS specializations and shared object
lifetimes with three independent importers.
Function templates and members of class templates also share ordinary and
thread-local statics for supported dependent signatures. Run
`CXX=g++-16 sh tests/native_module_local.sh ./ftlc` for concurrent first use
and thread teardown across module boundaries.
Run `CXX=g++-16 sh tests/native_module_template_odr.sh ./ftlc` to check
template redeclarations, overloads and per-unit internal linkage.
Non-inline explicit variable and function specializations are defined by
their owning object. Run `CXX=g++-16 sh tests/native_module_specializations.sh ./ftlc`
for examples of shared state and initialization in mixed object files.
Rebuild older interfaces before use. Arbitrary cross-module ODR checks,
full two-phase lookup and interactive mapper protocols
are outside this subset. Run `sh tests/native_modules.sh ./ftlc g++-16`,
`CXX=g++-16 sh tests/native_modules_abi.sh ./ftlc` and
`sh tests/native_module_cache.sh ./ftlc` for independent examples.

### CMake and module mapping

For a C++ project with a `CXX_MODULES` file set, CMake 3.28 or later and
Ninja, configure with the supplied toolchain. The toolchain enables
`-fmodules`, uses FTLC for both scanning and compilation, and selects
CMake's GCC-format file mapper.

```sh
cmake -S . -B build -G Ninja -DCMAKE_CXX_COMPILER=/absolute/path/to/ftlc \
    -DCMAKE_TOOLCHAIN_FILE=/absolute/path/to/docs/cmake/ftlc.cmake
cmake --build build
```

`-fmodules-ts` is an alias for `-fmodules`. Use `-fmodule-mapper=FILE` or
`CXX_MODULE_MAPPER` to supply one module name and path per line. An optional
first line `$root DIR` sets the base directory for relative paths.
`FILE?ID` selects lines whose first field is `ID`. Supply mappings for
the provider and direct imports. Direct mappings override locations saved
for transitive imports. Program, socket and pipe mappers are unsupported.
Mapped files contain FTLC interfaces even if a build tool names them
`.gcm`. Use separate build trees for different compilers. `-fmodule-only`
builds the interface without generating the provider object. Build the
object separately before linking. See `tests/native_module_cmake.sh`,
`tests/native_module_mapper.sh` and `tests/native_module_scan.sh`.

### Two-phase compilation

Use Clang-style commands to build an FTLC interface before generating
machine code. A `.pcm` produced by `--precompile` contains the provider's
preprocessed tokens, including its function definitions. Compiling that
file runs the FTLC frontend and backend without rereading the provider's
source. Supply dependencies in both phases.

```sh
ftlc -std=c++26 --precompile math.cppm -o math.pcm
ftlc -std=c++26 -O3 -c math.pcm -o math.o
ftlc -std=c++26 -fprebuilt-module-path=. main.cpp math.o -o main
```

Use `-x c++-module` to specify the input language. For a partition
`math:detail` use the filename `math-detail.pcm` in the prebuilt
directory. An explicit `-fmodule-file=NAME=FILE` overrides directory
lookup. `-fmodule-file=FILE` reads the module identity from the interface.
For a one-phase build, `-c -fmodule-output` produces an object and a
`.pcm` named after the source alongside it. These commands use FTLC's
own file format. Do not mix FTLC interface files with Clang or GCC files.
See `tests/native_module_precompile.sh`.

### Header units

```sh
printf '#define N 42\ninline int answer() { return N; }\n' > numbers.hpp
printf 'import "numbers.hpp";\nint main() { return answer() != N; }\n' > user.cpp
ftlc -std=c++26 -fmodules -fmodule-header -x c++-header numbers.hpp
ftlc -std=c++26 -fmodules user.cpp -o user
./user
```

Build dependencies before importers. Header units can import named modules
and other header units, and a named interface may use `export import "numbers.hpp";`.
An imported header contributes its final macro definitions at the import.
Importing a named module never re-exports those macros. Rebuild the header
unit after a dependency changes. FTLC validates the interfaces on each edge
of the import graph, including non-exported imports. Non-inline external
function definitions in a header unit remain unsupported.

```sh
ftlc -std=c++26 -fmodules -x c++-system-header vector
printf 'import <vector>;\nint main(){std::vector<int> v{42};return v[0]!=42;}\n' > use.cpp
ftlc -std=c++26 -fmodules use.cpp -o use
./use
```

`-x c++-system-header` and `-x c++-user-header` select angle and quote
search, respectively. The corresponding options are `-fmodule-header=system`
and `-fmodule-header=user`. Built-in units refer to the declarations in
FTLC's embedded library image by name and source hash. They use the same
standard-library subset as `import std;`.
They do not load the host's C++ headers or compiled module files.

Use `import std;` for qualified C++ library names, including `std::strlen`,
and `import std.compat;` for the corresponding global C names. Named
interfaces propagate this distinction through `export import`. Explicit
C headers and re-exported header units supply the corresponding global
names, while a provider's global module fragment remains private. A
private standard library import supplies names to the provider's inline
bodies without introducing `std` into an otherwise header-free consumer.
FTLC's implicit prelude still does not model all header dependencies or
the incidental transitive includes of a particular host C library.
Run `sh tests/native_module_std.sh ./ftlc` for the lookup checks.

On x86-64 Linux, native module builds use the GNU vector and string ABI
subsets described above, including for the header unit and importer.
Compile non-module FTLC objects sharing those containers with
`-fgnu-vector-abi -fgnu-string-abi`. Select the corresponding built-in
layout with `-fno-gnu-vector-abi` or `-fno-gnu-string-abi` consistently
for every producer and consumer. Rebuild older interface files.
See `tests/native_header_units.sh`, `tests/native_module_graph.sh` and
`tests/native_module_system.sh` for command lines and GCC comparisons.

## C++26 reflection and expansion statements

Use `-std=c++26 -freflection` and `#include <meta>` for the experimental
reflection subset. Use fully qualified `std::meta` names. Expressions such
as `^^Record` can be queried in constant evaluation. The supported queries
include member and base enumeration, offsets, identifiers, enum values and
selected class template arguments. Splice a type with `typename [:info:]`
or access a field with `object.[:field:]`. Layout results describe FTLC's
types, including its own standard library.

Expansion statements support arrays, pairs, tuples, selected constant lists,
reflection sequences and custom tuple-like types with member or ADL `get`.
For supported iterator ranges, the iteration count must be a constant
expression of at most 1048576 steps. Iterators and sentinels must have
trivial destruction. Annotations and code injection remain outside the subset.
See `tests/expansion_custom.sh` and `tests/reflection_context.sh` for
examples including standalone `consteval` blocks.
See `tests/expansion_statement.sh`, `tests/reflection.sh`,
`tests/reflection_consteval.sh` and `tests/reflection_templates.sh`.

## Language and target

```sh
ftlc -std=c17 main.c                    # C standard (default gnu23)
ftlc -std=c++26 main.cpp                # C++ is C++23; c++26 adds contracts
ftlc -I inc -D NAME=1 main.c            # headers from inc; define NAME as 1
ftlc -march=x86-64 main.c               # any x86-64 CPU (default: haswell)
ftlc -fsanitize=undefined main.c        # check for undefined behavior at run time
```

## Warnings and diagnostics

```sh
ftlc -Wall -Wextra main.c       # more warnings
ftlc -Wno-sign-compare main.c   # one warning off, by the [-W...] name it prints
ftlc -Werror main.c             # warnings as errors
ftlc --fix main.c               # apply the suggested fixes, build nothing (--fix-dry-run: a diff)
ftlc --diagnostics-format=json main.c   # one JSON object per diagnostic
```

See [diagnostics](diagnostics.md).

## Other commands

```sh
ftlc upgrade                    # install the newest release (x86-64 or arm64 Linux, macOS on Apple silicon)
ftlc upgrade --check            # only say whether there is one
```

`ftlc upgrade <version>` installs that release, newer or older. `--force` reinstalls this version, or installs
the latest release when it is older than this one.
