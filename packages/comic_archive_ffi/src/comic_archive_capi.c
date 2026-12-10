#include "comic_archive_capi.h"
#include "libarchive/archive.h"
#include "libarchive/archive_entry.h"

#include <errno.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>

struct CaArchive {
  char* path;
  int32_t dup_fd; /* duplicated fd >= 0 if opened from fd, else -1 */
  char* passphrase;
  struct archive* stream;
  int32_t cursor; /* raw_index of last header read on stream, -1 if none */
};

static void set_err(char* err_buf, int32_t err_len, const char* msg) {
  if (!err_buf || err_len <= 0) return;
  if (!msg) msg = "unknown error";
  snprintf(err_buf, (size_t)err_len, "%s", msg);
}

static struct archive* open_underlying(CaArchive* ca, char* err_buf, int32_t err_len) {
  struct archive* a = archive_read_new();
  if (!a) {
    set_err(err_buf, err_len, "archive_read_new failed");
    return NULL;
  }

  archive_read_support_format_7zip(a);
  archive_read_support_format_rar(a);
  archive_read_support_format_rar5(a);
  archive_read_support_format_tar(a);
  archive_read_support_format_zip(a);
  archive_read_support_filter_none(a);
  archive_read_support_filter_gzip(a);
  archive_read_support_filter_xz(a);

  if (ca->passphrase && ca->passphrase[0] != '\0') {
    archive_read_add_passphrase(a, ca->passphrase);
  }

  int r;
  if (ca->path) {
    r = archive_read_open_filename(a, ca->path, 65536);
  } else if (ca->dup_fd >= 0) {
    if (lseek(ca->dup_fd, 0, SEEK_SET) < 0) {
      set_err(err_buf, err_len, "lseek on fd failed");
      archive_read_free(a);
      return NULL;
    }
    r = archive_read_open_fd(a, ca->dup_fd, 65536);
  } else {
    set_err(err_buf, err_len, "invalid archive source");
    archive_read_free(a);
    return NULL;
  }

  if (r != ARCHIVE_OK) {
    set_err(err_buf, err_len, archive_error_string(a));
    archive_read_free(a);
    return NULL;
  }

  return a;
}

CA_EXPORT CaArchive* ca_open(
    const char* path,
    int32_t fd,
    const char* passphrase,
    char* err_buf,
    int32_t err_len) {
  CaArchive* ca = (CaArchive*)calloc(1, sizeof(CaArchive));
  if (!ca) {
    set_err(err_buf, err_len, "out of memory");
    return NULL;
  }
  ca->dup_fd = -1;
  ca->cursor = -1;

  if (path && path[0] != '\0') {
    ca->path = strdup(path);
    if (!ca->path) {
      free(ca);
      set_err(err_buf, err_len, "out of memory");
      return NULL;
    }
  } else if (fd >= 0) {
    ca->dup_fd = dup(fd);
    if (ca->dup_fd < 0) {
      free(ca);
      set_err(err_buf, err_len, strerror(errno));
      return NULL;
    }
  } else {
    free(ca);
    set_err(err_buf, err_len, "neither path nor fd provided");
    return NULL;
  }

  if (passphrase && passphrase[0] != '\0') {
    ca->passphrase = strdup(passphrase);
  }

  /* Validate archive can be opened immediately */
  ca->stream = open_underlying(ca, err_buf, err_len);
  if (!ca->stream) {
    ca_close(ca);
    return NULL;
  }

  return ca;
}

CA_EXPORT int32_t ca_list_entries(
    CaArchive* ca,
    CaEntryInfo** out_entries,
    char* err_buf,
    int32_t err_len) {
  if (!ca || !out_entries) {
    set_err(err_buf, err_len, "invalid arguments");
    return -1;
  }
  *out_entries = NULL;

  struct archive* a = open_underlying(ca, err_buf, err_len);
  if (!a) return -2;

  int32_t cap = 64;
  int32_t count = 0;
  CaEntryInfo* arr = (CaEntryInfo*)calloc((size_t)cap, sizeof(CaEntryInfo));
  if (!arr) {
    archive_read_free(a);
    set_err(err_buf, err_len, "out of memory");
    return -3;
  }

  struct archive_entry* entry = NULL;
  int32_t raw_idx = 0;
  while (1) {
    int r = archive_read_next_header(a, &entry);
    if (r == ARCHIVE_EOF) break;
    if (r != ARCHIVE_OK && r != ARCHIVE_WARN) {
      set_err(err_buf, err_len, archive_error_string(a));
      ca_free_entries(arr, count);
      archive_read_free(a);
      return -4;
    }

    if (count >= cap) {
      int32_t new_cap = cap * 2;
      CaEntryInfo* grown = (CaEntryInfo*)realloc(arr, (size_t)new_cap * sizeof(CaEntryInfo));
      if (!grown) {
        ca_free_entries(arr, count);
        archive_read_free(a);
        set_err(err_buf, err_len, "out of memory");
        return -5;
      }
      arr = grown;
      cap = new_cap;
    }

    /* Prefer locale-independent UTF-8 pathname so CJK names in 7z/UTF-8 ZIP
     * are never lost under default "C" locale; fall back to raw pathname bytes
     * for legacy non-UTF-8 archives (e.g. Shift-JIS / GBK ZIP). */
    const char* name = archive_entry_pathname_utf8(entry);
    if (!name || name[0] == '\0') {
      name = archive_entry_pathname(entry);
    }
    size_t nlen = name ? strlen(name) : 0;
    uint8_t* name_copy = (uint8_t*)malloc(nlen + 1);
    if (!name_copy) {
      ca_free_entries(arr, count);
      archive_read_free(a);
      set_err(err_buf, err_len, "out of memory");
      return -6;
    }
    if (nlen > 0) memcpy(name_copy, name, nlen);
    name_copy[nlen] = 0;

    unsigned int ftype = archive_entry_filetype(entry) & AE_IFMT;
    arr[count].raw_index = raw_idx;
    arr[count].raw_name = name_copy;
    arr[count].raw_name_len = (int32_t)nlen;
    arr[count].size = archive_entry_size_is_set(entry) ? (int64_t)archive_entry_size(entry) : -1;
    arr[count].is_regular_file = (ftype == AE_IFREG || ftype == 0) ? 1 : 0;
    arr[count].is_encrypted = archive_entry_is_data_encrypted(entry) ? 1 : 0;
    count++;
    raw_idx++;
  }

  archive_read_free(a);
  *out_entries = arr;
  return count;
}

CA_EXPORT void ca_free_entries(CaEntryInfo* entries, int32_t count) {
  if (!entries) return;
  for (int32_t i = 0; i < count; i++) {
    free((void*)entries[i].raw_name);
  }
  free(entries);
}

CA_EXPORT int32_t ca_read_entry(
    CaArchive* ca,
    int32_t target_raw_index,
    int64_t max_bytes,
    uint8_t** out_buf,
    int64_t* out_len,
    char* err_buf,
    int32_t err_len) {
  if (!ca || !out_buf || !out_len || target_raw_index < 0 || max_bytes <= 0) {
    set_err(err_buf, err_len, "invalid arguments");
    return -1;
  }
  *out_buf = NULL;
  *out_len = 0;

  if (!ca->stream || ca->cursor >= target_raw_index) {
    if (ca->stream) {
      archive_read_free(ca->stream);
      ca->stream = NULL;
    }
    ca->stream = open_underlying(ca, err_buf, err_len);
    if (!ca->stream) return -2;
    ca->cursor = -1;
  }

  struct archive_entry* entry = NULL;
  while (ca->cursor < target_raw_index) {
    /* Intentionally avoid explicit archive_read_data_skip():
     * archive_read_next_header skips unread non-solid 7z entries via fast seek. */
    int r = archive_read_next_header(ca->stream, &entry);
    if (r == ARCHIVE_EOF) {
      set_err(err_buf, err_len, "entry index out of range");
      return -3;
    }
    if (r != ARCHIVE_OK && r != ARCHIVE_WARN) {
      set_err(err_buf, err_len, archive_error_string(ca->stream));
      archive_read_free(ca->stream);
      ca->stream = NULL;
      ca->cursor = -1;
      return -4;
    }
    ca->cursor++;
  }

  if (archive_entry_size_is_set(entry) && archive_entry_size(entry) > max_bytes) {
    set_err(err_buf, err_len, "entry exceeds max allowed size");
    return -5;
  }

  int64_t hint = archive_entry_size_is_set(entry) ? (int64_t)archive_entry_size(entry) : 65536;
  if (hint < 4096) hint = 4096;
  if (hint > max_bytes) hint = max_bytes;

  int64_t cap = hint;
  int64_t total = 0;
  uint8_t* buf = (uint8_t*)malloc((size_t)cap);
  if (!buf) {
    set_err(err_buf, err_len, "out of memory");
    return -6;
  }

  while (1) {
    if (total == max_bytes) {
      /* Probe 1 byte to distinguish exact-limit EOF from actual overflow. */
      uint8_t probe = 0;
      la_ssize_t pn = archive_read_data(ca->stream, &probe, 1);
      if (pn == 0) break;
      if (pn < 0) {
        set_err(err_buf, err_len, archive_error_string(ca->stream));
        free(buf);
        archive_read_free(ca->stream);
        ca->stream = NULL;
        ca->cursor = -1;
        return -9;
      }
      free(buf);
      set_err(err_buf, err_len, "decompressed size exceeds max allowed limit");
      return -7;
    }

    if (cap - total < 65536 && cap < max_bytes) {
      int64_t new_cap = cap * 2;
      if (new_cap > max_bytes || new_cap < cap) new_cap = max_bytes;
      uint8_t* grown = (uint8_t*)realloc(buf, (size_t)new_cap);
      if (!grown) {
        free(buf);
        set_err(err_buf, err_len, "out of memory");
        return -8;
      }
      buf = grown;
      cap = new_cap;
    }
    size_t to_read = (size_t)(cap - total);
    if (to_read > 65536) to_read = 65536;
    la_ssize_t n = archive_read_data(ca->stream, buf + total, to_read);
    if (n == 0) break;
    if (n < 0) {
      set_err(err_buf, err_len, archive_error_string(ca->stream));
      free(buf);
      archive_read_free(ca->stream);
      ca->stream = NULL;
      ca->cursor = -1;
      return -9;
    }
    total += (int64_t)n;
  }

  *out_buf = buf;
  *out_len = total;
  return 0;
}

CA_EXPORT void ca_free_buffer(uint8_t* buf) {
  free(buf);
}

CA_EXPORT void ca_close(CaArchive* ca) {
  if (!ca) return;
  if (ca->stream) {
    archive_read_free(ca->stream);
    ca->stream = NULL;
  }
  if (ca->dup_fd >= 0) {
    close(ca->dup_fd);
    ca->dup_fd = -1;
  }
  free(ca->path);
  free(ca->passphrase);
  free(ca);
}
