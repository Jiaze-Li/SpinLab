// Moves a Swift test process into one private temporary folder before any test runs, however it was
// started (`swift test`, a filter, Xcode), and deletes it when the process exits normally.
// scripts/test_files.py does the same for Python and script tests. If the folder cannot be set up
// the process stops: no folder, no tests.
//
// Isolated on purpose: C and libSystem only, no SpinLab module, and part of the test bundle only.
#include "TestFilesBoundary.h"
#include "TestRunGuard.h"
#include <errno.h>
#include <fcntl.h>
#include <ftw.h>
#include <limits.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>

static char folder[PATH_MAX];
static char cache_folder[PATH_MAX];
static int created_own = 0;

const char *spinlab_test_files_folder(void) { return folder; }

static void stop(const char *what) {
    fprintf(stderr, "TestFilesBoundary: %s (%s); no test runs without its private folder\n", what, strerror(errno));
    _exit(70);
}

static int remove_entry(const char *path, const struct stat *sb, int typeflag, struct FTW *ftwbuf) {
    (void)sb;
    (void)ftwbuf;
    if (typeflag == FTW_DP || typeflag == FTW_DNR) {
        if (rmdir(path) != 0) {
            chmod(path, 0700);
            rmdir(path);
        }
    } else {
        if (unlink(path) != 0) {
#ifdef __APPLE__
            chflags(path, 0);
#endif
            chmod(path, 0600);
            unlink(path);
        }
    }
    return 0;
}

static void remove_tree(const char *root) {
    if (!root[0]) return;
    struct stat info;
    if (lstat(root, &info) != 0 || !S_ISDIR(info.st_mode) || info.st_uid != getuid()) return;
    nftw(root, remove_entry, 64, FTW_DEPTH | FTW_PHYS);
}

__attribute__((destructor)) static void leave(void) {
    if (!created_own) return;
    remove_tree(folder);
    remove_tree(cache_folder);
}

__attribute__((constructor)) static void enter(void) {
    struct stat info;
    const char *parent = getenv("SPINLAB_TEST_FILES");  // a child of a test process shares its folder
    if (parent && stat(parent, &info) == 0 && S_ISDIR(info.st_mode)) {
        strlcpy(folder, parent, sizeof folder);
        guard_test_run(folder);
        return;
    }
    char now[PATH_MAX];
    unsetenv("DIRHELPER_USER_DIR_SUFFIX");
    if (!confstr(_CS_DARWIN_USER_TEMP_DIR, folder, sizeof folder) ||
        !confstr(_CS_DARWIN_USER_CACHE_DIR, cache_folder, sizeof cache_folder))
        stop("cannot find the temporary folder");
    // An ancestor with digits can look like a batch or a temperature to filename rules.
    char name[] = "spinlab-tests.XXXXXXXXXXXXXXXX";
    for (char *p = strchr(name, '.') + 1; *p; p++) *p = 'a' + arc4random_uniform(26);
    if (strlcat(folder, name, sizeof folder) >= sizeof folder ||
        strlcat(cache_folder, name, sizeof cache_folder) >= sizeof cache_folder) {
        errno = ENAMETOOLONG;
        stop("private folder path too long");
    }
    if (mkdir(folder, 0700)) stop("cannot create the private folder");
    if (mkdir(cache_folder, 0700)) {
        int error = errno;
        rmdir(folder);  // only the empty folder we just created
        errno = error;
        stop("cannot create the private cache folder");
    }
    created_own = 1;

    char slash[PATH_MAX];
    snprintf(slash, sizeof slash, "%s/", folder);
    setenv("SPINLAB_TEST_FILES", folder, 1);
    setenv("TMPDIR", slash, 1);
    setenv("DIRHELPER_USER_DIR_SUFFIX", name, 1);
    guard_test_run(folder);
    if (!confstr(_CS_DARWIN_USER_TEMP_DIR, now, sizeof now) || strcmp(now, slash))
        stop("macOS still uses the shared temporary folder");
}
