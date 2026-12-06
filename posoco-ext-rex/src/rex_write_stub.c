// Best-effort stderr write for OSC 7501 program-status sequences.
// Keep libc/Win32 symbols behind a prefixed FFI name so moonc prototypes
// never collide with system headers.
#include <stddef.h>

#ifdef _WIN32
#include <io.h>
int rex_ffi_write_stderr(const char *buf, int len) {
  if (!buf || len <= 0) return 0;
  return _write(2, buf, (unsigned int)len);
}
#else
#include <unistd.h>
int rex_ffi_write_stderr(const char *buf, int len) {
  if (!buf || len <= 0) return 0;
  return (int)write(2, buf, (size_t)len);
}
#endif
