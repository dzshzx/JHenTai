#ifndef COMIC_ARCHIVE_CAPI_H
#define COMIC_ARCHIVE_CAPI_H

#include <stdint.h>

#if defined(__GNUC__) || defined(__clang__)
#define CA_EXPORT __attribute__((visibility("default"))) __attribute__((used))
#else
#define CA_EXPORT
#endif

#ifdef __cplusplus
extern "C" {
#endif

typedef struct CaArchive CaArchive;

typedef struct {
  int32_t raw_index;
  const uint8_t* raw_name;
  int32_t raw_name_len;
  int64_t size;
  int32_t is_regular_file;
  int32_t is_encrypted;
} CaEntryInfo;

/* Open an archive by file path or POSIX fd (pass fd >= 0 and path == NULL for fd mode).
 * Passphrase may be NULL. Returns NULL on error and writes message to err_buf. */
CA_EXPORT CaArchive* ca_open(
    const char* path,
    int32_t fd,
    const char* passphrase,
    char* err_buf,
    int32_t err_len);

/* Scan all entries in the archive without decompressing payload.
 * Returns number of entries (>= 0) on success, or negative error code on failure.
 * Writes an array of CaEntryInfo into *out_entries (caller frees via ca_free_entries). */
CA_EXPORT int32_t ca_list_entries(
    CaArchive* archive,
    CaEntryInfo** out_entries,
    char* err_buf,
    int32_t err_len);

CA_EXPORT void ca_free_entries(CaEntryInfo* entries, int32_t count);

/* Read entry at target_raw_index into a newly allocated buffer.
 * Reuses the open forward stream when target_raw_index > current cursor;
 * reopens the underlying archive only when seeking backwards.
 * Enforces max_bytes guard against decompression bombs.
 * Returns 0 on success, negative error code on failure. */
CA_EXPORT int32_t ca_read_entry(
    CaArchive* archive,
    int32_t target_raw_index,
    int64_t max_bytes,
    uint8_t** out_buf,
    int64_t* out_len,
    char* err_buf,
    int32_t err_len);

CA_EXPORT void ca_free_buffer(uint8_t* buf);

CA_EXPORT void ca_close(CaArchive* archive);

#ifdef __cplusplus
}
#endif

#endif /* COMIC_ARCHIVE_CAPI_H */
