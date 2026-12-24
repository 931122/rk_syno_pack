#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

#define XZ_MT_BIN   "/usr/local/bin/xz-mt"
#define XZ_ORIG_BIN "/usr/bin/xz.orig"

static const char *base_name(const char *path) {
    const char *slash = strrchr(path, '/');
    return slash ? slash + 1 : path;
}

int main(int argc, char **argv) {
    int is_decompress = 0;
    int has_threads = 0;
    int skip_inject = 0;

    if (argc > 0 && argv[0]) {
        const char *bn = base_name(argv[0]);
        if (strcmp(bn, "unxz") == 0 || strcmp(bn, "xzcat") == 0 ||
            strcmp(bn, "unlzma") == 0 || strcmp(bn, "lzcat") == 0) {
            is_decompress = 1;
        }
    }

    for (int i = 1; i < argc; i++) {
        const char *a = argv[i];
        if (!a || a[0] != '-' || a[1] == '\0') {
            continue;
        }
        if (strcmp(a, "--") == 0) {
            break;
        }
        if (a[1] == '-') {
            if (strcmp(a, "--decompress") == 0 || strcmp(a, "--uncompress") == 0 ||
                strcmp(a, "--test") == 0) {
                is_decompress = 1;
            } else if (strcmp(a, "--threads") == 0) {
                has_threads = 1;
                i++;
            } else if (strncmp(a, "--threads=", 10) == 0) {
                has_threads = 1;
            } else if (strcmp(a, "--version") == 0 || strcmp(a, "--help") == 0 ||
                       strcmp(a, "--long-help") == 0 || strcmp(a, "--list") == 0 ||
                       strcmp(a, "--info-memory") == 0 || strcmp(a, "--robot") == 0) {
                skip_inject = 1;
            } else if (strcmp(a, "--format") == 0 || strcmp(a, "--check") == 0 ||
                       strcmp(a, "--suffix") == 0 || strcmp(a, "--files") == 0 ||
                       strcmp(a, "--files0") == 0 || strcmp(a, "--memlimit") == 0 ||
                       strcmp(a, "--memlimit-compress") == 0 ||
                       strcmp(a, "--memlimit-decompress") == 0 ||
                       strcmp(a, "--memlimit-mt-decompress") == 0 ||
                       strcmp(a, "--block-size") == 0 || strcmp(a, "--block-list") == 0 ||
                       strcmp(a, "--flush-timeout") == 0 || strcmp(a, "--filters") == 0) {
                i++;
            }
            continue;
        }
        for (const char *p = a + 1; *p; p++) {
            char c = *p;
            if (c == 'd' || c == 't') {
                is_decompress = 1;
            } else if (c == 'T') {
                has_threads = 1;
                if (p[1] == '\0') i++;
                break;
            } else if (c == 'V' || c == 'h' || c == 'H' || c == 'l') {
                skip_inject = 1;
            } else if (c == 'F' || c == 'C' || c == 'S' || c == 'M') {
                if (p[1] == '\0') i++;
                break;
            }
        }
    }

    int use_mt = (access(XZ_MT_BIN, X_OK) == 0);
    const char *target = use_mt ? XZ_MT_BIN : XZ_ORIG_BIN;

    if (use_mt && is_decompress && !has_threads && !skip_inject) {
        char **new_argv = (char **)malloc((size_t)(argc + 2) * sizeof(char *));
        if (new_argv) {
            new_argv[0] = argv[0];
            new_argv[1] = "-T0";
            for (int i = 1; i < argc; i++) {
                new_argv[i + 1] = argv[i];
            }
            new_argv[argc + 1] = NULL;
            execv(target, new_argv);
            free(new_argv);
        }
    }

    execv(target, argv);
    if (strcmp(target, XZ_ORIG_BIN) != 0) {
        execv(XZ_ORIG_BIN, argv);
    }
    perror("xz wrapper execv failed");
    return 127;
}
