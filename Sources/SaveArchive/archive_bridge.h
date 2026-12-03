#ifndef NT_ARCHIVE_BRIDGE_H
#define NT_ARCHIVE_BRIDGE_H

#include <stdint.h>
#include <sys/types.h>

/* The macOS SDK exposes libarchive in its linker stub but does not ship its headers.
 * Minimal declarations of the upstream public libarchive 3 ABI used by SaveTransfer. */
struct archive;
struct archive_entry;
struct archive *archive_read_new(void);
int archive_read_support_filter_none(struct archive *);
int archive_read_support_format_zip_seekable(struct archive *);
int archive_read_open_fd(struct archive *, int, size_t);
int archive_read_next_header(struct archive *, struct archive_entry **);
ssize_t archive_read_data(struct archive *, void *, size_t);
int archive_read_free(struct archive *);
mode_t archive_entry_filetype(struct archive_entry *);
int64_t archive_entry_size(struct archive_entry *);
const char *archive_entry_pathname_utf8(struct archive_entry *);
const char *archive_entry_symlink(struct archive_entry *);
const char *archive_entry_hardlink(struct archive_entry *);

#endif
