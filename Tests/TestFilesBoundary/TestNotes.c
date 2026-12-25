// Notes about what a test process cannot see in itself: how long work waited before it got a thread. Only when
// scripts/swift_test_watchdog.py asks for them (SPINLAB_TEST_NOTES names the file). When a test fails,
// scripts/test_failure_record.py puts them next to the failure; after a pass they are deleted unread.
//
// A thread of its own hands an empty block to each of three places every quarter of a second and measures when it
// starts. Tests share these places, so a test that gave up waiting may have waited for a thread and not for its answer.
#include "TestFilesBoundary.h"
#include <dispatch/dispatch.h>
#include <dlfcn.h>
#include <fcntl.h>
#include <pthread.h>
#include <pthread/qos.h>
#include <stdio.h>
#include <stdlib.h>
#include <time.h>
#include <unistd.h>

#define LOOK_EVERY 0.25
#define WORTH_A_NOTE 0.5

static int notes = -1;

static double seconds(clockid_t clock) {
    struct timespec t;
    clock_gettime(clock, &t);
    return (double)t.tv_sec + (double)t.tv_nsec / 1e9;
}

bool spinlab_test_notes_wanted(void) { return notes >= 0; }

void spinlab_test_note(const char *kind, const char *test_file, const char *text) {
    if (notes < 0) return;
    char line[2048];
    int length = snprintf(line, sizeof line, "%d\t%.3f\t%s\t%s\t%s\n", getpid(), seconds(CLOCK_REALTIME), kind, test_file, text);
    if (length >= (int)sizeof line) {
        length = sizeof line - 1;
        line[length - 1] = '\n';
    }
    (void)!write(notes, line, (size_t)length);  // one write, so notes of several threads do not mix
}

struct place {
    const char *kind;
    dispatch_queue_t queue;  // none: the threads of Swift tasks
    double handed_in;
    bool noted;
    _Atomic double started;  // 0 while the block waits
};

typedef void (*swift_task)(void *, void (*)(void *));
static swift_task in_a_swift_task;  // Tests/SpinLabAppTests/Support/LayoutNotes.swift

static void start(void *place) { ((struct place *)place)->started = seconds(CLOCK_UPTIME_RAW); }

static void hand_in(struct place *place) {
    place->started = 0;
    place->noted = false;
    place->handed_in = seconds(CLOCK_UPTIME_RAW);
    if (place->queue)
        dispatch_async_f(place->queue, place, start);
    else
        in_a_swift_task(place, start);
}

static void note_seconds(const char *kind, const char *what, double length) {
    char text[64];
    snprintf(text, sizeof text, "%s %.2f", what, length);
    spinlab_test_note(kind, "-", text);
}

static void *look(void *unused) {
    pthread_setname_np("spinlab-test-notes");
    static struct place places[] = {{.kind = "queue"}, {.kind = "main"}, {.kind = "tasks"}};
    places[0].queue = dispatch_get_global_queue(QOS_CLASS_DEFAULT, 0);
    places[1].queue = dispatch_get_main_queue();
    in_a_swift_task = (swift_task)dlsym(RTLD_DEFAULT, "spinlab_start_in_a_swift_task");
    const int count = in_a_swift_task ? 3 : 2;
    spinlab_test_note("began", "-", in_a_swift_task ? "queue main tasks" : "queue main");
    for (int i = 0; i < count; i++) hand_in(&places[i]);
    double asleep = seconds(CLOCK_MONOTONIC_RAW) - seconds(CLOCK_UPTIME_RAW);  // the first clock runs on while the Mac sleeps
    for (;;) {
        double before = seconds(CLOCK_UPTIME_RAW);
        usleep((useconds_t)(LOOK_EVERY * 1e6));
        double now = seconds(CLOCK_UPTIME_RAW), sleep_now = seconds(CLOCK_MONOTONIC_RAW) - now;
        if (now - before - LOOK_EVERY >= WORTH_A_NOTE) note_seconds("paused", "for", now - before - LOOK_EVERY);
        if (sleep_now - asleep >= WORTH_A_NOTE) note_seconds("slept", "for", sleep_now - asleep);
        asleep = sleep_now;
        for (int i = 0; i < count; i++) {
            struct place *place = &places[i];
            double started = place->started, waited = (started ? started : now) - place->handed_in;
            if (started) {
                if (waited >= WORTH_A_NOTE) note_seconds(place->kind, "waited", waited);
                hand_in(place);
            } else if (waited >= WORTH_A_NOTE && !place->noted) {
                place->noted = true;
                note_seconds(place->kind, "waiting", waited);
            }
        }
    }
    return unused;
}

__attribute__((constructor)) static void begin(void) {
    const char *path = getenv("SPINLAB_TEST_NOTES");
    if (!path) return;
    notes = open(path, O_WRONLY | O_CREAT | O_APPEND | O_CLOEXEC, 0600);
    if (notes < 0) return;
    pthread_attr_t attributes;
    pthread_t thread;
    pthread_attr_init(&attributes);
    pthread_attr_setdetachstate(&attributes, PTHREAD_CREATE_DETACHED);
    pthread_attr_set_qos_class_np(&attributes, QOS_CLASS_USER_INITIATED, 0);
    pthread_create(&thread, &attributes, look, NULL);
}
