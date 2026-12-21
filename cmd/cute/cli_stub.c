#include <stdio.h>
#include <stdlib.h>
#include <stdint.h>
#include <string.h>
#include <dirent.h>
#include <sys/stat.h>
#include "moonbit.h"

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
} DynBuf;

static void dynbuf_append(DynBuf* b, const char* s, size_t n) {
  if (b->len + n + 1 > b->cap) {
    size_t ncap = b->cap == 0 ? 4096 : b->cap * 2;
    while (ncap < b->len + n + 1) ncap *= 2;
    char* nd = (char*)realloc(b->data, ncap);
    if (!nd) return;
    b->data = nd;
    b->cap = ncap;
  }
  memcpy(b->data + b->len, s, n);
  b->len += n;
  b->data[b->len] = '\0';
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
  if (depth > 32) return;
  size_t full_len = strlen(root) + (rel[0] ? strlen(rel) + 1 : 0) + 1;
  char* full = (char*)malloc(full_len);
  if (!full) return;
  if (rel[0]) snprintf(full, full_len, "%s/%s", root, rel);
  else snprintf(full, full_len, "%s", root);

  DIR* dir = opendir(full);
  if (!dir) {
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
      free(child_rel);
      free(child_full);
      continue;
    }
    if (rel[0]) snprintf(child_rel, child_rel_len, "%s/%s", rel, name);
    else snprintf(child_rel, child_rel_len, "%s", name);
    snprintf(child_full, child_full_len, "%s/%s", full, name);

    struct stat st;
    if (lstat(child_full, &st) == 0) {
      if (S_ISDIR(st.st_mode)) {
        walk_dir_rec(root, child_rel, out, depth + 1);
      } else if (S_ISREG(st.st_mode) && is_analyzable_file(name)) {
        dynbuf_append(out, child_rel, strlen(child_rel));
        dynbuf_append(out, "\n", 1);
      }
    }
    free(child_rel);
    free(child_full);
  }
  closedir(dir);
  free(full);
}

moonbit_bytes_t nodecute_walk_dir_utf8(moonbit_bytes_t root_b) {
  char* root = bytes_to_cstr(root_b);
  if (!root) return moonbit_make_bytes(0, 0);
  DynBuf out = { NULL, 0, 0 };
  walk_dir_rec(root, "", &out, 0);
  free(root);
  moonbit_bytes_t res = moonbit_make_bytes((int32_t)out.len, 0);
  if (out.len > 0) memcpy(res, out.data, out.len);
  free(out.data);
  return res;
}

moonbit_bytes_t nodecute_read_file_bytes(moonbit_bytes_t path_b) {
  char* p = bytes_to_cstr(path_b);
  if (!p) return moonbit_make_bytes(0, 0);
  FILE* f = fopen(p, "rb");
  free(p);
  if (!f) return moonbit_make_bytes(0, 0);
  if (fseek(f, 0, SEEK_END) != 0) {
    fclose(f);
    return moonbit_make_bytes(0, 0);
  }
  long sz = ftell(f);
  if (sz <= 0) {
    fclose(f);
    return moonbit_make_bytes(0, 0);
  }
  /* Cap at 8 MiB per scanned file to keep analysis bounded */
  const long max_sz = 8 * 1024 * 1024;
  if (sz > max_sz) sz = max_sz;
  rewind(f);
  moonbit_bytes_t res = moonbit_make_bytes((int32_t)sz, 0);
  size_t nread = fread(res, 1, (size_t)sz, f);
  fclose(f);
  if ((long)nread < sz) {
    moonbit_bytes_t trimmed = moonbit_make_bytes((int32_t)nread, 0);
    if (nread > 0) memcpy(trimmed, res, nread);
    return trimmed;
  }
  return res;
}
