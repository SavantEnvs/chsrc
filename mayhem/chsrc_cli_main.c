/*
 * mayhem/chsrc_cli_main.c — file-input driver for the real chsrc CLI (src/chsrc-main.c).
 *
 * chsrc's main() is compiled unchanged except renamed (-Dmain=chsrc_original_main); this wrapper is
 * a SEPARATE object with the real main. It is an AFL file-input target: one process per input, so
 * chsrc's own exit() calls on error paths simply end the run (no longjmp, no exit wrapping).
 *
 *   chsrc-cli uv    <file>   stage <file> as ./uv.toml or ./pyproject.toml (first byte picks) and run
 *                            `chsrc get|set -dry -scope=project uv...` (second byte picks the command)
 *   chsrc-cli cargo <file>   stage <file> as config.toml, CARGO_HOME=<staging dir>, run `chsrc get cargo`
 *   chsrc-cli argv  <file>   split <file> on '\n' into the command line (`chsrc <cmd> -dry -no-color ...`)
 *
 * Staged files go into a fresh private directory, mkdtemp("$TMPDIR/chsrc-fuzz.XXXXXX") (TMPDIR
 * defaults to /tmp), and the process chdir()s there before chsrc runs, so it never depends on the
 * cwd Mayhem starts it in being writable (during coverage collection it can be the read-only image
 * dir, which left the uv/cargo modes at 6-9 edges). Each input gets its own empty directory, so no
 * file survives from one input to the next; an atexit() handler removes it (chsrc's own exit()
 * calls run it too). A staging failure abort()s: it is an environment fault, and a silent return
 * would again look like a healthy run that never reaches chsrc.
 * `-dry` is always passed, so set/reset only print what they would do and never touch the system.
 * The argv mode refuses the `measure`/`cesu` commands (and their aliases): they run curl speed tests
 * against real mirrors over the network.
 */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

int chsrc_original_main (int argc, char const *argv[]);

static char *
read_all (const char *path, size_t *len)
{
  FILE *f = fopen (path, "rb");
  if (!f) return NULL;
  size_t cap = 4096, n = 0;
  char *buf = malloc (cap + 1);
  size_t r;
  while ((r = fread (buf + n, 1, cap - n, f)) > 0)
    {
      n += r;
      if (n == cap) { cap *= 2; buf = realloc (buf, cap + 1); }
    }
  fclose (f);
  buf[n] = '\0';
  *len = n;
  return buf;
}

static char stage_dir[4096];

static void
stage_cleanup (void)
{
  if (!stage_dir[0]) return;
  if (chdir ("/") != 0) return;
  static const char *names[] = {"uv.toml", "pyproject.toml", "config.toml", NULL};
  char path[sizeof stage_dir + 32];
  for (int i = 0; names[i]; i++)
    {
      snprintf (path, sizeof path, "%s/%s", stage_dir, names[i]);
      unlink (path);
    }
  rmdir (stage_dir);
  stage_dir[0] = '\0';
}

/* Create the private staging dir and chdir into it; abort() if that is impossible. */
static void
stage_enter (void)
{
  const char *tmp = getenv ("TMPDIR");
  if (!tmp || !*tmp) tmp = "/tmp";
  if ((size_t) snprintf (stage_dir, sizeof stage_dir, "%s/chsrc-fuzz.XXXXXX", tmp) >= sizeof stage_dir)
    { fprintf (stderr, "chsrc-cli: TMPDIR too long\n"); abort (); }
  if (!mkdtemp (stage_dir)) { perror ("chsrc-cli: mkdtemp"); abort (); }
  atexit (stage_cleanup);
  if (chdir (stage_dir) != 0) { perror ("chsrc-cli: chdir"); abort (); }
}

static void
write_file (const char *path, const char *data, size_t len)
{
  FILE *f = fopen (path, "wb");
  if (!f) { perror (path); abort (); }
  if (len && fwrite (data, 1, len, f) != len) { perror (path); abort (); }
  if (fclose (f) != 0) { perror (path); abort (); }
}

static int
mode_uv (const char *data, size_t len)
{
  if (len < 2) return 0;
  unsigned char sel = (unsigned char) data[0], cmd = (unsigned char) data[1];
  const char *name = (sel & 1) ? "pyproject.toml" : "uv.toml";
  /* chsrc prefers ./uv.toml over ./pyproject.toml; the staging dir is fresh, so only `name` exists. */
  stage_enter ();
  write_file (name, data + 2, len - 2);

  switch (cmd % 4)
    {
    case 0:
      {
        const char *av[] = {"chsrc", "get", "-no-color", "-scope=project", "uv", NULL};
        return chsrc_original_main (5, av);
      }
    case 1:
      {
        const char *av[] = {"chsrc", "set", "-dry", "-no-color", "-scope=project", "uv-pypi-index", "https://e.x/simple", NULL};
        return chsrc_original_main (7, av);
      }
    case 2:
      {
        const char *av[] = {"chsrc", "set", "-dry", "-no-color", "-scope=project", "uv-python-build", "https://e.x/pbs", NULL};
        return chsrc_original_main (7, av);
      }
    default:
      {
        const char *av[] = {"chsrc", "get", "-no-color", "-scope=project", "uv-python-build", NULL};
        return chsrc_original_main (5, av);
      }
    }
}

static int
mode_cargo (const char *data, size_t len)
{
  stage_enter ();
  write_file ("config.toml", data, len);
  setenv ("CARGO_HOME", stage_dir, 1);
  const char *av[] = {"chsrc", "get", "-no-color", "cargo", NULL};
  return chsrc_original_main (4, av);
}

static int
mode_argv (char *data, size_t len)
{
  enum { MAXARGS = 8 };
  const char *fields[MAXARGS];
  int nf = 0;
  char *p = data;
  while (nf < MAXARGS && p < data + len)
    {
      char *nl = memchr (p, '\n', (size_t) (data + len - p));
      if (nl) *nl = '\0';
      fields[nf++] = p;
      if (!nl) break;
      p = nl + 1;
    }
  if (nf == 0) return 0;

  static const char *denied[] = {"m", "mea", "measure", "c", "ce", "cesu", NULL};
  for (int i = 0; denied[i]; i++)
    if (strcmp (fields[0], denied[i]) == 0) return 0;

  const char *av[MAXARGS + 4];
  int ac = 0;
  av[ac++] = "chsrc";
  av[ac++] = fields[0];
  av[ac++] = "-dry";
  av[ac++] = "-no-color";
  for (int i = 1; i < nf; i++) av[ac++] = fields[i];
  av[ac] = NULL;
  return chsrc_original_main (ac, av);
}

int
main (int argc, char **argv)
{
  if (argc != 3)
    {
      fprintf (stderr, "usage: %s uv|cargo|argv <input-file>\n", argv[0]);
      return 2;
    }
  size_t len = 0;
  char *data = read_all (argv[2], &len);
  if (!data) { perror (argv[2]); return 2; }

  if (strcmp (argv[1], "uv") == 0) return mode_uv (data, len);
  if (strcmp (argv[1], "cargo") == 0) return mode_cargo (data, len);
  if (strcmp (argv[1], "argv") == 0) return mode_argv (data, len);
  fprintf (stderr, "unknown mode %s\n", argv[1]);
  return 2;
}
