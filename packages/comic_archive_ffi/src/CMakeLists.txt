cmake_minimum_required(VERSION 3.10)
project(comic_archive_ffi LANGUAGES C)

file(GLOB LZMA_SOURCES
  "${CMAKE_CURRENT_SOURCE_DIR}/third_party/liblzma/check/*.c"
  "${CMAKE_CURRENT_SOURCE_DIR}/third_party/liblzma/common/*.c"
  "${CMAKE_CURRENT_SOURCE_DIR}/third_party/liblzma/delta/*.c"
  "${CMAKE_CURRENT_SOURCE_DIR}/third_party/liblzma/lz/*.c"
  "${CMAKE_CURRENT_SOURCE_DIR}/third_party/liblzma/lzma/*.c"
  "${CMAKE_CURRENT_SOURCE_DIR}/third_party/liblzma/rangecoder/*.c"
  "${CMAKE_CURRENT_SOURCE_DIR}/third_party/liblzma/simple/*.c"
)

file(GLOB LIBARCHIVE_SOURCES
  "${CMAKE_CURRENT_SOURCE_DIR}/third_party/libarchive/*.c"
)

add_library(comic_archive_ffi SHARED
  "${CMAKE_CURRENT_SOURCE_DIR}/comic_archive_capi.c"
  ${LZMA_SOURCES}
  ${LIBARCHIVE_SOURCES}
)

target_include_directories(comic_archive_ffi PRIVATE
  "${CMAKE_CURRENT_SOURCE_DIR}"
  "${CMAKE_CURRENT_SOURCE_DIR}/third_party"
  "${CMAKE_CURRENT_SOURCE_DIR}/third_party/libarchive"
  "${CMAKE_CURRENT_SOURCE_DIR}/third_party/liblzma/api"
  "${CMAKE_CURRENT_SOURCE_DIR}/third_party/liblzma/common_inc"
  "${CMAKE_CURRENT_SOURCE_DIR}/third_party/liblzma/common"
  "${CMAKE_CURRENT_SOURCE_DIR}/third_party/liblzma/check"
  "${CMAKE_CURRENT_SOURCE_DIR}/third_party/liblzma/lz"
  "${CMAKE_CURRENT_SOURCE_DIR}/third_party/liblzma/rangecoder"
  "${CMAKE_CURRENT_SOURCE_DIR}/third_party/liblzma/lzma"
  "${CMAKE_CURRENT_SOURCE_DIR}/third_party/liblzma/delta"
  "${CMAKE_CURRENT_SOURCE_DIR}/third_party/liblzma/simple"
)

target_compile_definitions(comic_archive_ffi PRIVATE
  HAVE_CONFIG_H=1
  LIBARCHIVE_STATIC=1
)

target_compile_options(comic_archive_ffi PRIVATE
  -O2
  -fPIC
  -ffunction-sections
  -fdata-sections
  -w
)

target_link_options(comic_archive_ffi PRIVATE
  -Wl,--gc-sections
)

target_link_libraries(comic_archive_ffi PRIVATE z)
