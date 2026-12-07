/*
 * mayhem/fuzz_xy_string.c — libFuzzer harness for lib/xy.h, chsrc's header-only string/path/container
 * library (maintained standalone; upstream's own test is test/xy.c, which includes xy.h the same way).
 *
 * The input is split on NUL into up to three strings (text, pattern, replacement) which are fed to the
 * string helpers chsrc uses on config-file contents and argv: xy_strcat/xy_2strcat (the function fixed
 * in upstream 41d1775fb9), xy_str_gsub, xy_str_find, xy_str_next_nonempty_line, prefix/suffix
 * deletion, strip, number parsing and path normalisation/joining.
 *
 * State: xy_init() runs once (it only records the OS and colour settings, which no call below
 * changes). Nothing else persists between inputs; xy.h never frees by design, and LeakSanitizer is
 * off at build time (mayhem/lsan_off.c).
 */
#include "xy.h"

int
LLVMFuzzerTestOneInput (const uint8_t *data, size_t size)
{
  static bool inited = false;
  if (!inited)
    {
      xy_init ();
      inited = true;
    }

  char *buf = malloc (size + 3);
  memcpy (buf, data, size);
  buf[size] = buf[size + 1] = buf[size + 2] = '\0';

  /* Up to three NUL-separated strings; missing ones are empty. */
  const char *s[3];
  const char *p = buf, *end = buf + size;
  for (int i = 0; i < 3; i++)
    {
      s[i] = p;
      if (p <= end) p += strlen (p) + 1;
      if (p > end + 1) p = end + 1;
    }
  const char *text = s[0], *pat = s[1], *rep = s[2];

  /* Every char* below is documented "return caller-free" in xy.h; freeing them keeps one input's
     allocations from accumulating into the next (xy.h itself never frees). */
#define XY_TAKE(expr) free ((void *) (expr))
  XY_TAKE (xy_strcat (3, text, pat, rep));
  XY_TAKE (xy_strcat (5, rep, text, "/", pat, text));
  XY_TAKE (xy_2strcat (text, pat));

  if (*pat) XY_TAKE (xy_str_gsub (text, pat, rep));
  XyStrFindResult_t f = xy_str_find (text, pat);
  if (f.found && f.end < strlen (text))
    {
      /* chsrc's Cargo recipe pattern: next line after a match, minus a prefix and suffix */
      char *line = xy_str_next_nonempty_line (text + f.end + 1);
      char *a = xy_str_delete_prefix (line, rep);
      char *b = xy_str_delete_suffix (a, rep);
      free (line); free (a); free (b);
    }
  XY_TAKE (xy_str_next_nonempty_line (text));
  XY_TAKE (xy_str_delete_prefix (text, pat));
  XY_TAKE (xy_str_delete_suffix (text, pat));
  XY_TAKE (xy_str_strip (text));
  (void) xy_str_start_with (text, pat);
  (void) xy_str_end_with (text, pat);
  (void) xy_streql_ic (text, pat);
  (void) xy_str2int (text);
  (void) xy_str2float (pat);
  XY_TAKE (xy_normalize_path (text));
  XY_TAKE (xy_path_join (text, pat));
  XY_TAKE (xy_parent_dir (text));

  free (buf);
  return 0;
}
