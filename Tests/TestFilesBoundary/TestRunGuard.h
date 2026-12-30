// A SwiftPM helper may have its own process group and outlive both swift test and the watchdog.
#include <dirent.h>
#include <errno.h>
#include <fcntl.h>
#include <pthread.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/file.h>
#include <sys/stat.h>
#include <sys/statvfs.h>
#include <unistd.h>

static int owner_fd = -1;
static const char *run_folder;
static pid_t original_parent;

static int unsafe_space(uint64_t available, int starting) {
    return available < (starting ? 50000000000ULL : 40000000000ULL);
}

static int over_budget(uint64_t entries, uint64_t bytes) {
    return entries >= 50000 || bytes >= 5000000000ULL;
}

static void guard_failure(const char *reason) {
    dprintf(STDERR_FILENO, "SpinLab test stopped: %s\n", reason);
    _exit(75);
}

static void check_owner(void) {
    if (owner_fd >= 0 && (flock(owner_fd, LOCK_SH | LOCK_NB) == 0 || errno != EWOULDBLOCK))
        guard_failure("watchdog gone");
    if (getppid() != original_parent) guard_failure("test parent gone");
}

// Stream entries rather than materialising an already oversized directory. Never follow links.
static void count_files(int fd, unsigned depth, uint64_t *entries, uint64_t *bytes) {
    // Permission-fault tests briefly remove directory access. Retry the next scan.
    if (fd < 0 && (errno == EACCES || errno == EPERM)) return;
    if (fd < 0 && (errno == ENOENT || errno == ENOTDIR || errno == ELOOP)) return;
    DIR *dir = fd < 0 ? NULL : fdopendir(fd);
    if (!dir || depth > 128) guard_failure("cannot inspect test directory");
    // On APFS the directory link count saturates at 65535. Reject a huge flat
    // fixture tree before walking even the first child.
    struct stat directory;
    if (fstat(fd, &directory)) guard_failure("cannot inspect directory size");
    if (directory.st_nlink >= 50002) guard_failure("temporary storage limit");
    for (;;) {
        errno = 0;
        struct dirent *item = readdir(dir);
        if (!item) {
            if (errno) guard_failure("cannot read test directory");
            break;
        }
        const char *name = item->d_name;
        if (!strcmp(name, ".") || !strcmp(name, "..")) continue;
        struct stat st;
        if (fstatat(fd, name, &st, AT_SYMLINK_NOFOLLOW)) {
            if (errno == ENOENT) continue;
            if (errno == EACCES || errno == EPERM) break;
            guard_failure("cannot inspect test file");
        }
        *bytes += (uint64_t)st.st_blocks * 512;
        if (over_budget(++*entries, *bytes)) guard_failure("temporary storage limit");
        if (S_ISDIR(st.st_mode))
            count_files(openat(fd, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC),
                        depth + 1, entries, bytes);
    }
    closedir(dir);
}

static void check_space(int starting) {
    struct statvfs fs;
    if (statvfs(run_folder, &fs)) guard_failure("unknown free space");
    // Hosted CI has smaller disposable volumes. Keep its per-run limits.
    if (!getenv("GITHUB_ACTIONS") && unsafe_space((uint64_t)fs.f_bavail * fs.f_frsize, starting))
        guard_failure("low disk space");
}

static void *guard_loop(void *unused) {
    for (unsigned tick = 0; ; tick++) {
        check_owner();
        if (tick % 4 == 0) check_space(0);
        usleep(250000);
    }
    return NULL;
}

// A slow metadata walk must never delay owner-loss detection.
static void *scan_loop(void *unused) {
    for (;;) {
        uint64_t entries = 0, bytes = 0;
        int fd = open(run_folder, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC);
        if (fd < 0) guard_failure("test folder gone");
        count_files(fd, 0, &entries, &bytes);
        sleep(3);
    }
    return NULL;
}

static void guard_test_run(const char *path) {
    run_folder = path;
    original_parent = getppid();
    const char *lease = getenv("SPINLAB_WATCHDOG_LEASE");
    if (lease) {
        int dir = open(lease, O_RDONLY | O_DIRECTORY | O_CLOEXEC);
        int active = openat(dir, "helpers", O_RDONLY | O_CLOEXEC);
        owner_fd = openat(dir, "owner", O_RDONLY | O_CLOEXEC);
        close(dir);
        // Retain the shared helper lock until process exit, even after reparenting.
        if (owner_fd < 0 || active < 0 || flock(active, LOCK_SH | LOCK_NB))
            guard_failure("cannot register helper");
        check_owner();
    }
    check_space(1);
    pthread_t thread;
    if (pthread_create(&thread, NULL, guard_loop, NULL)) guard_failure("cannot start test guard");
    pthread_detach(thread);
    if (pthread_create(&thread, NULL, scan_loop, NULL)) guard_failure("cannot start storage guard");
    pthread_detach(thread);
}
