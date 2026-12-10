#import "ComicArchiveFfiPlugin.h"
#import "comic_archive_capi.h"

/* Prevent Xcode release dead-code stripping from removing FFI C symbols. */
__attribute__((used)) static const void* _comic_archive_ffi_keep_refs[] = {
    (const void*)&ca_open,
    (const void*)&ca_list_entries,
    (const void*)&ca_free_entries,
    (const void*)&ca_read_entry,
    (const void*)&ca_free_buffer,
    (const void*)&ca_close,
};

@implementation ComicArchiveFfiSymbolKeep
+ (void)keepSymbols {
  (void)_comic_archive_ffi_keep_refs;
}
@end
