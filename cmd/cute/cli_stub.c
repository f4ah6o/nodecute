#include <stdio.h>
#include <stdlib.h>
#include <stdint.h>
#include <string.h>
#include <dirent.h>
#include <errno.h>
#include <sys/stat.h>
#include "moonbit.h"

#define NODECUTE_MAX_WALK_DEPTH 32
#define NODECUTE_MAX_FILE_BYTES (8UL * 1024UL * 1024UL)

void nodecute_eprintln_utf8(moonbit_bytes_t msg) {
  int32_t len = Moonbit_array_length(msg);
  if (len > 0) {
    fwrite(msg, 1, (size_t)len, stderr);
  }
  fputc('\n', stderr);
  fflush(stderr);
}

void nodecute_exit(int32_t code) {
  exit((int)code);
}

static char* bytes_to_cstr(moonbit_bytes_t b) {
  int32_t len = Moonbit_array_length(b);
  char* s = (char*)malloc((size_t)len + 1);
  if (!s) return NULL;
  if (len > 0) memcpy(s, b, (size_t)len);
  s[len] = '\0';
  return s;
}

int32_t nodecute_is_dir_utf8(moonbit_bytes_t path_b) {
  char* p = bytes_to_cstr(path_b);
  if (!p) return 0;
  struct stat st;
  int ok = (stat(p, &st) == 0 && S_ISDIR(st.st_mode)) ? 1 : 0;
  free(p);
  return ok;
}

typedef struct {
  char* data;
  size_t len;
  size_t cap;
  int failed;
} DynBuf;

static void dynbuf_append(DynBuf* b, const char* s, size_t n) {
  if (b->failed) return;
  if (b->len + n + 1 > b->cap) {
    size_t ncap = b->cap == 0 ? 4096 : b->cap * 2;
    while (ncap < b->len + n + 1) {
      if (ncap > SIZE_MAX / 2) {
        b->failed = 1;
        return;
      }
      ncap *= 2;
    }
    char* nd = (char*)realloc(b->data, ncap);
    if (!nd) {
      b->failed = 1;
      return;
    }
    b->data = nd;
    b->cap = ncap;
  }
  memcpy(b->data + b->len, s, n);
  b->len += n;
  b->data[b->len] = '\0';
}

static void emit_record(DynBuf* out, const char* tag, const char* rel, const char* detail) {
  dynbuf_append(out, tag, strlen(tag));
  dynbuf_append(out, "\t", 1);
  dynbuf_append(out, rel, strlen(rel));
  if (detail && detail[0]) {
    dynbuf_append(out, "\t", 1);
    dynbuf_append(out, detail, strlen(detail));
  }
  dynbuf_append(out, "\n", 1);
}

static int ends_with(const char* s, const char* suf) {
  size_t sl = strlen(s), sufl = strlen(suf);
  return sl >= sufl && strcmp(s + sl - sufl, suf) == 0;
}

static int is_analyzable_file(const char* name) {
  return strcmp(name, "package.json") == 0 ||
    ends_with(name, ".js") ||
    ends_with(name, ".cjs") ||
    ends_with(name, ".mjs") ||
    ends_with(name, ".ts") ||
    ends_with(name, ".cts") ||
    ends_with(name, ".mts") ||
    ends_with(name, ".jsx") ||
    ends_with(name, ".tsx") ||
    ends_with(name, ".node");
}

static void walk_dir_rec(const char* root, const char* rel, DynBuf* out, int depth) {
  if (depth > NODECUTE_MAX_WALK_DEPTH) {
    emit_record(out, "D", rel[0] ? rel : ".", "depth_limit_exceeded");
    return;
  }
  size_t full_len = strlen(root) + (rel[0] ? strlen(rel) + 1 : 0) + 1;
  char* full = (char*)malloc(full_len);
  if (!full) {
    emit_record(out, "E", rel[0] ? rel : ".", "oom");
    return;
  }
  if (rel[0]) snprintf(full, full_len, "%s/%s", root, rel);
  else snprintf(full, full_len, "%s", root);

  DIR* dir = opendir(full);
  if (!dir) {
    emit_record(out, "E", rel[0] ? rel : ".", "opendir_failed");
    free(full);
    return;
  }
  struct dirent* ent;
  while ((ent = readdir(dir)) != NULL) {
    const char* name = ent->d_name;
    if (strcmp(name, ".") == 0 || strcmp(name, "..") == 0 || strcmp(name, ".git") == 0) {
      continue;
    }
    size_t child_rel_len = (rel[0] ? strlen(rel) + 1 : 0) + strlen(name) + 1;
    char* child_rel = (char*)malloc(child_rel_len);
    size_t child_full_len = strlen(full) + 1 + strlen(name) + 1;
    char* child_full = (char*)malloc(child_full_len);
    if (!child_rel || !child_full) {
      emit_record(out, "E", rel[0] ? rel : ".", "oom");
      free(child_rel);
      free(child_full);
      continue;
    }
    if (rel[0]) snprintf(child_rel, child_rel_len, "%s/%s", rel, name);
    else snprintf(child_rel, child_rel_len, "%s", name);
    snprintf(child_full, child_full_len, "%s/%s", full, name);

    struct stat st;
    if (lstat(child_full, &st) != 0) {
      emit_record(out, "E", child_rel, "lstat_failed");
    } else if (S_ISLNK(st.st_mode)) {
      emit_record(out, "S", child_rel, "symlink_skipped");
    } else if (S_ISDIR(st.st_mode)) {
      walk_dir_rec(root, child_rel, out, depth + 1);
    } else if (S_ISREG(st.st_mode) && is_analyzable_file(name)) {
      emit_record(out, "F", child_rel, NULL);
    }
    free(child_rel);
    free(child_full);
  }
  closedir(dir);
  free(full);
}

/*
 * Walk root up to NODECUTE_MAX_WALK_DEPTH and emit typed line records:
 *   F\t<rel>             analyzable regular file
 *   D\t<rel>\t<reason>   depth limit exceeded (directory not descended)
 *   S\t<rel>\t<reason>   symlink skipped (not followed)
 *   E\t<rel>\t<reason>   walk/stat/alloc error
 */
moonbit_bytes_t nodecute_walk_dir_report_utf8(moonbit_bytes_t root_b) {
  char* root = bytes_to_cstr(root_b);
  if (!root) {
    const char* err = "E\t.\toom\n";
    moonbit_bytes_t res = moonbit_make_bytes((int32_t)strlen(err), 0);
    memcpy(res, err, strlen(err));
    return res;
  }
  DynBuf out = { NULL, 0, 0, 0 };
  walk_dir_rec(root, "", &out, 0);
  free(root);
  if (out.failed) {
    free(out.data);
    const char* err = "E\t.\twalk_buffer_oom\n";
    moonbit_bytes_t res = moonbit_make_bytes((int32_t)strlen(err), 0);
    memcpy(res, err, strlen(err));
    return res;
  }
  moonbit_bytes_t res = moonbit_make_bytes((int32_t)out.len, 0);
  if (out.len > 0) memcpy(res, out.data, out.len);
  free(out.data);
  return res;
}

static moonbit_bytes_t make_read_result(uint8_t status, uint64_t orig_size, const uint8_t* payload, size_t payload_len) {
  /* 9-byte header: [status, orig_size_le_u64 (8 bytes)] + payload bytes */
  moonbit_bytes_t res = moonbit_make_bytes((int32_t)(9 + payload_len), 0);
  res[0] = status;
  for (int i = 0; i < 8; i++) {
    res[1 + i] = (uint8_t)((orig_size >> (i * 8)) & 0xFF);
  }
  if (payload_len > 0 && payload != NULL) {
    memcpy(res + 9, payload, payload_len);
  }
  return res;
}

/*
 * Status codes:
 *   0 = Complete
 *   1 = Truncated (file exceeds 8 MiB cap; payload holds first 8 MiB)
 *   2 = OpenFailed
 *   3 = StatOrSeekFailed
 *   4 = ShortRead
 *   5 = OutOfMemory
 *   6 = NotRegularFile
 */
moonbit_bytes_t nodecute_read_file_report_bytes(moonbit_bytes_t path_b) {
  char* p = bytes_to_cstr(path_b);
  if (!p) return make_read_result(5, 0, NULL, 0);
  FILE* f = fopen(p, "rb");
  free(p);
  if (!f) return make_read_result(2, 0, NULL, 0);

  struct stat st;
  if (fstat(fileno(f), &st) != 0) {
    fclose(f);
    return make_read_result(3, 0, NULL, 0);
  }
  if (!S_ISREG(st.st_mode)) {
    fclose(f);
    return make_read_result(6, 0, NULL, 0);
  }
  if (st.st_size < 0) {
    fclose(f);
    return make_read_result(3, 0, NULL, 0);
  }
  uint64_t orig_size = (uint64_t)st.st_size;
  if (orig_size == 0) {
    fclose(f);
    return make_read_result(0, 0, NULL, 0);
  }

  uint8_t status = 0;
  size_t to_read = (size_t)orig_size;
  if (orig_size > (uint64_t)NODECUTE_MAX_FILE_BYTES) {
    status = 1;
    to_read = (size_t)NODECUTE_MAX_FILE_BYTES;
  }

  uint8_t* buf = (uint8_t*)malloc(to_read);
  if (!buf) {
    fclose(f);
    return make_read_result(5, orig_size, NULL, 0);
  }
  size_t nread = fread(buf, 1, to_read, f);
  int read_err = ferror(f);
  fclose(f);

  if (read_err || nread < to_read) {
    status = 4;
  }
  moonbit_bytes_t res = make_read_result(status, orig_size, buf, nread);
  free(buf);
  return res;
}
