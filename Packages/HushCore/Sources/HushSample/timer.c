#include "HushSample.h"

#include <errno.h>
#include <sys/event.h>

int hush_timer_make(void) {
    return kqueue();
}

void hush_timer_arm(int timer, uint64_t deadline) {
    struct kevent64_s change = {
        .ident = 1,
        .filter = EVFILT_TIMER,
        .flags = EV_ADD | EV_ENABLE | EV_ONESHOT,
        // The kernel coalesces a plain timer's fire by milliseconds, so NOTE_CRITICAL asks for the precise one.
        .fflags = NOTE_MACHTIME | NOTE_ABSOLUTE | NOTE_CRITICAL,
        .data = (int64_t)deadline,
    };
    kevent64(timer, &change, 1, NULL, 0, KEVENT_FLAG_IMMEDIATE, NULL);
}

void hush_timer_cancel(int timer) {
    struct kevent64_s change = {.ident = 1, .filter = EVFILT_TIMER, .flags = EV_DELETE};
    kevent64(timer, &change, 1, NULL, 0, KEVENT_FLAG_IMMEDIATE, NULL);
}

int hush_timer_wait(int timer) {
    struct kevent64_s event;
    for (;;) {
        int count = kevent64(timer, NULL, 0, &event, 1, KEVENT_FLAG_NONE, NULL);
        if (count > 0) {
            return 1;
        }
        if (count < 0 && errno != EINTR) {
            return 0;
        }
    }
}
