Pod::Spec.new do |s|
  s.name             = 'comic_archive_ffi'
  s.version          = '0.1.0'
  s.summary          = 'Read-only comic archive FFI plugin (libarchive + liblzma).'
  s.description      = 'Minimal read-only comic archive reader supporting 7z, RAR4/RAR5, TAR, and ZIP via Dart FFI.'
  s.homepage         = 'https://github.com/dzshzx/JHenTai'
  s.license          = { :type => 'BSD' }
  s.author           = { 'JHenTai' => 'noreply@github.com' }
  s.source           = { :path => '.' }

  s.source_files = [
    'Classes/**/*.{h,m}',
    'native_src/comic_archive_capi.c',
    'native_src/third_party/libarchive/*.c',
    'native_src/third_party/liblzma/**/*.c',
  ]
  s.preserve_paths = [
    'native_src/**/*.h',
  ]
  s.public_header_files = 'Classes/**/*.h'
  s.dependency 'Flutter'
  s.platform = :ios, '15.0'
  s.libraries = 'z'

  s.pod_target_xcconfig = {
    'DEFINES_MODULE' => 'YES',
    'GCC_PREPROCESSOR_DEFINITIONS' => '$(inherited) HAVE_CONFIG_H=1 LIBARCHIVE_STATIC=1',
    'GCC_WARN_INHIBIT_ALL_WARNINGS' => 'YES',
    'HEADER_SEARCH_PATHS' => [
      '"$(PODS_TARGET_SRCROOT)/native_src"',
      '"$(PODS_TARGET_SRCROOT)/native_src/third_party"',
      '"$(PODS_TARGET_SRCROOT)/native_src/third_party/libarchive"',
      '"$(PODS_TARGET_SRCROOT)/native_src/third_party/liblzma/api"',
      '"$(PODS_TARGET_SRCROOT)/native_src/third_party/liblzma/common_inc"',
      '"$(PODS_TARGET_SRCROOT)/native_src/third_party/liblzma/common"',
      '"$(PODS_TARGET_SRCROOT)/native_src/third_party/liblzma/check"',
      '"$(PODS_TARGET_SRCROOT)/native_src/third_party/liblzma/lz"',
      '"$(PODS_TARGET_SRCROOT)/native_src/third_party/liblzma/rangecoder"',
      '"$(PODS_TARGET_SRCROOT)/native_src/third_party/liblzma/lzma"',
      '"$(PODS_TARGET_SRCROOT)/native_src/third_party/liblzma/delta"',
      '"$(PODS_TARGET_SRCROOT)/native_src/third_party/liblzma/simple"',
    ].join(' '),
  }
end
