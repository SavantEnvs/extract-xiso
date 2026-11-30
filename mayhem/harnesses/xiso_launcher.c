/*
 * File-input launcher for extract-xiso's extract (-x) and rewrite (-r) modes.
 *
 * Usage: xiso_extract <image>   |   xiso_rewrite <image>
 *
 * Both modes write to the filesystem, and extract mode fails on a subdirectory that already exists,
 * so each run gets a fresh private scratch directory ($TMPDIR, default /tmp, via mkdtemp) that is
 * removed at exit (atexit, so it also runs when extract-xiso calls exit()). The result of a run
 * therefore depends only on its input file.
 *
 * extract-xiso.c is compiled unchanged with -Dmain=xiso_main and this file supplies main(), which
 * calls upstream's main() with the same arguments a user would pass on the command line:
 *   extract: extract-xiso -Q -x -d <scratch>/out <image>
 *   rewrite: extract-xiso -Q -r -d <scratch>/out <scratch>/in.iso   (a copy: -r renames its input to *.old)
 */
#define _XOPEN_SOURCE 700
#include <fcntl.h>
#include <ftw.h>
#include <limits.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>

int xiso_main(int argc, char **argv);

static char s_scratch[PATH_MAX];

static int rm_entry(const char *path, const struct stat *sb, int flag, struct FTW *ftw) {
	(void)sb; (void)flag; (void)ftw;
	return remove(path);
}

static void cleanup(void) {
	if (s_scratch[0]) {
		if (chdir("/") != 0) { /* nftw below uses an absolute path either way */ }
		nftw(s_scratch, rm_entry, 32, FTW_DEPTH | FTW_PHYS);
	}
}

#ifdef XISO_REWRITE
static int copy_file(const char *from, const char *to) {
	char buf[65536];
	ssize_t n;
	int in = open(from, O_RDONLY), out;
	if (in < 0) { perror(from); return -1; }
	out = open(to, O_WRONLY | O_CREAT | O_TRUNC, 0644);
	if (out < 0) { perror(to); close(in); return -1; }
	while ((n = read(in, buf, sizeof buf)) > 0)
		if (write(out, buf, (size_t)n) != n) { perror(to); n = -1; break; }
	close(in);
	close(out);
	return n < 0 ? -1 : 0;
}
#endif

int main(int argc, char **argv) {
	const char *tmp = getenv("TMPDIR");
	char out[PATH_MAX], *image;

	if (argc != 2) {
		fprintf(stderr, "usage: %s <xiso image>\n", argv[0]);
		return 2;
	}
	if (!tmp || !*tmp) tmp = "/tmp";
	snprintf(s_scratch, sizeof s_scratch, "%s/xiso-scratch-XXXXXX", tmp);
	if (!mkdtemp(s_scratch)) { perror("mkdtemp"); s_scratch[0] = 0; return 2; }
	atexit(cleanup);
	snprintf(out, sizeof out, "%s/out", s_scratch);

#ifdef XISO_REWRITE
	static char copy[PATH_MAX];
	snprintf(copy, sizeof copy, "%s/in.iso", s_scratch);
	if (copy_file(argv[1], copy) != 0) return 2;
	if (mkdir(out, 0755) != 0) { perror(out); return 2; }
	image = copy;
	char *args[] = { "extract-xiso", "-Q", "-r", "-d", out, image, NULL };
#else
	image = argv[1];
	char *args[] = { "extract-xiso", "-Q", "-x", "-d", out, image, NULL };
#endif
	return xiso_main((int)(sizeof args / sizeof *args) - 1, args);
}
