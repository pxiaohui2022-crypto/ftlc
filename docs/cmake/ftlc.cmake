# C++ module builds using CMake's GCC-format file mapper and Ninja dyndep.
# The compiler and its ABI are checked by CMake's normal try_compile steps.
list(APPEND CMAKE_TRY_COMPILE_PLATFORM_VARIABLES CMAKE_CXX_COMPILER)
if(NOT CMAKE_CXX_COMPILER)
  find_program(CMAKE_CXX_COMPILER NAMES ftlc REQUIRED)
endif()
execute_process(COMMAND "${CMAKE_CXX_COMPILER}" --version OUTPUT_VARIABLE _version
                RESULT_VARIABLE _rc OUTPUT_STRIP_TRAILING_WHITESPACE)
if(NOT _rc EQUAL 0 OR NOT _version MATCHES "^ftlc ([0-9]+\\.[0-9]+\\.[0-9]+)")
  message(FATAL_ERROR "This toolchain requires FTLC, got ${_version}")
endif()
set(CMAKE_CXX_COMPILER_ID_RUN TRUE)
set(CMAKE_CXX_COMPILER_ID FTLC)
set(CMAKE_CXX_COMPILER_VERSION "${CMAKE_MATCH_1}")
set(CMAKE_CXX_FLAGS_INIT "-fmodules")
# Let CMake inspect the native linker's actual runtime dependencies,
# including those selected by find_package(OpenMP).
set(CMAKE_CXX_VERBOSE_FLAG "-v")
set(CMAKE_CXX_FLAGS_RELEASE_INIT "-O3 -DNDEBUG")
set(CMAKE_CXX_FLAGS_MINSIZEREL_INIT "-Os -DNDEBUG")
set(CMAKE_CXX_FLAGS_DEBUG_INIT "-O0")
set(CMAKE_CXX_STANDARD_COMPUTED_DEFAULT 23)
set(CMAKE_CXX_EXTENSIONS_COMPUTED_DEFAULT OFF)
set(CMAKE_CXX_STANDARD_DEFAULT 23)
set(CMAKE_CXX_EXTENSIONS_DEFAULT OFF)
set(CMAKE_CXX_COMPILE_FEATURES cxx_std_20 cxx_std_23 cxx_std_26)
foreach(year 20 23 26)
  set(CMAKE_CXX${year}_STANDARD_COMPILE_OPTION "-std=c++${year}")
  set(CMAKE_CXX${year}_EXTENSION_COMPILE_OPTION "-std=gnu++${year}")
  set(CMAKE_CXX${year}_COMPILE_FEATURES cxx_std_${year})
endforeach()
string(CONCAT CMAKE_CXX_SCANDEP_SOURCE
  "<CMAKE_CXX_COMPILER> <DEFINES> <INCLUDES> <FLAGS> -E -x c++ <SOURCE>"
  " -MT <DYNDEP_FILE> -MD -MF <DEP_FILE>"
  " -fdeps-file=<DYNDEP_FILE> -fdeps-target=<OBJECT> -fdeps-format=p1689r5"
  " -o <PREPROCESSED_SOURCE>")
set(CMAKE_CXX_MODULE_MAP_FORMAT "gcc")
set(CMAKE_CXX_MODULE_MAP_FLAG "-fmodule-mapper=<MODULE_MAP_FILE> -x c++")
set(CMAKE_CXX_MODULE_BMI_ONLY_FLAG "-fmodule-only")
set(CMAKE_DEPFILE_FLAGS_CXX "-MD -MT <DEP_TARGET> -MF <DEP_FILE>")
