#include <stdio.h>
#include <stdlib.h>
#include <stdint.h>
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
