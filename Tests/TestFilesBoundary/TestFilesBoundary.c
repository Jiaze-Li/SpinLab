// Moves a Swift test process into one private temporary folder before any test runs, however it was
// started (`swift test`, a filter, Xcode). scripts/test_files_reaper.sh, a process of its own, deletes
// the folder when this process ends, also after a crash or a kill. scripts/test_files.py does the same
// for Python and script tests. If the folder cannot be set up the process stops: no folder, no tests.
//
// Isolated on purpose: C and libSystem only, no SpinLab module, and part of the test bundle only.
#include "TestFilesBoundary.h"
#include "TestRunGuard.h"
#include <errno.h>
#include <fcntl.h>
#include <limits.h>
#include <signal.h>
#include <spawn.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <sys/wait.h>
#include <unistd.h>

extern char **environ;
static char folder[PATH_MAX];

const char *spinlab_test_files_folder(void) { return folder; }

static void stop(const char *what) {
    fprintf(stderr, "TestFilesBoundary: %s (%s); no test runs without its private folder\n", what, strerror(errno));
    _exit(70);
}

static void start_reaper(char *temp, char *cache) {
    char reaper[PATH_MAX];
    if (!realpath(__FILE__, reaper)) stop("cannot find its own source file");
    for (int level = 0; level < 3; level++) *strrchr(reaper, '/') = 0;  // the repository
    strlcat(reaper, "/scripts/test_files_reaper.sh", sizeof reaper);

    int lifeline[2];  // the reaper waits until our end is closed; it is never used, only held
    if (pipe(lifeline) || fcntl(lifeline[1], F_SETFD, FD_CLOEXEC)) stop("cannot create a pipe");
    posix_spawn_file_actions_t files;
    posix_spawnattr_t attributes;
    posix_spawn_file_actions_init(&files);
    posix_spawn_file_actions_adddup2(&files, lifeline[0], STDIN_FILENO);
    posix_spawn_file_actions_addopen(&files, STDOUT_FILENO, "/dev/null", O_WRONLY, 0);
    posix_spawn_file_actions_addinherit_np(&files, STDERR_FILENO);
    posix_spawnattr_init(&attributes);
    posix_spawnattr_setflags(&attributes, POSIX_SPAWN_SETSID | POSIX_SPAWN_CLOEXEC_DEFAULT);
    char *arguments[] = {reaper, temp, cache, NULL};
    pid_t child;
    int status = 0;
    errno = posix_spawn(&child, reaper, &files, &attributes, arguments, environ);
    if (errno) stop("cannot start the reaper");
    while (waitpid(child, &status, 0) < 0)
        if (errno != EINTR) stop("lost the reaper");
    if (status) stop("the reaper refused the folder");
    close(lifeline[0]);
}

__attribute__((constructor)) static void enter(void) {
    struct stat info;
    const char *parent = getenv("SPINLAB_TEST_FILES");  // a child of a test process shares its folder
    if (parent && stat(parent, &info) == 0 && S_ISDIR(info.st_mode)) {
        strlcpy(folder, parent, sizeof folder);
        guard_test_run(folder);
        return;
    }
    char cache[PATH_MAX], now[PATH_MAX];
    unsetenv("DIRHELPER_USER_DIR_SUFFIX");
    if (!confstr(_CS_DARWIN_USER_TEMP_DIR, folder, sizeof folder) || !confstr(_CS_DARWIN_USER_CACHE_DIR, cache, sizeof cache))
        stop("cannot find the temporary folder");
    // An ancestor with digits can look like a batch or a temperature to filename rules.
    char name[] = "spinlab-tests.XXXXXXXXXXXXXXXX";
    for (char *p = strchr(name, '.') + 1; *p; p++) *p = 'a' + arc4random_uniform(26);
    if (strlcat(folder, name, sizeof folder) >= sizeof folder || strlcat(cache, name, sizeof cache) >= sizeof cache) {
        errno = ENAMETOOLONG;
        stop("private folder path too long");
    }
    if (mkdir(folder, 0700)) stop("cannot create the private folder");
    if (mkdir(cache, 0700)) {
        int error = errno;
        rmdir(folder);  // only the empty folder we just created
        errno = error;
        stop("cannot create the private cache folder");
    }
    start_reaper(folder, cache);

    char slash[PATH_MAX];
    snprintf(slash, sizeof slash, "%s/", folder);
    setenv("SPINLAB_TEST_FILES", folder, 1);
    setenv("TMPDIR", slash, 1);
    setenv("DIRHELPER_USER_DIR_SUFFIX", name, 1);
    guard_test_run(folder);
    if (!confstr(_CS_DARWIN_USER_TEMP_DIR, now, sizeof now) || strcmp(now, slash)) stop("macOS still uses the shared temporary folder");
}
