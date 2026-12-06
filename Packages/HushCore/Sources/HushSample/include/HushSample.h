#ifndef HUSH_SAMPLE_H
#define HUSH_SAMPLE_H

#include <mach/mach_types.h>
#include <stdatomic.h>
#include <stdint.h>

// One 64-bit value two threads share with no lock.
typedef struct hush_cell {
    _Atomic(uint64_t) value;
} hush_cell_t;

static inline uint64_t hush_cell_load(const hush_cell_t *cell) {
    return atomic_load_explicit(&cell->value, memory_order_acquire);
}

static inline void hush_cell_store(hush_cell_t *cell, uint64_t value) {
    atomic_store_explicit(&cell->value, value, memory_order_release);
}

typedef struct hush_sample {
    int count;       // frames written, 0 when the thread could not be read, -1 when `still` no longer held `expect`
    int state;       // the thread's run state from before the suspend: 1 running, 2 waiting, 0 anything else or unknown
    uint64_t cpu_ns; // the thread's user plus system CPU time from before the suspend, 0 when unknown
} hush_sample_t;

// Reads `thread`'s call stack: its pc first, then return addresses, innermost first, at most `max`.
// When `still` is not NULL, the stack is read only if `*still` equals `expect` once the thread is suspended.
// The calling thread can't sample itself, so passing its own port answers count 0.
hush_sample_t hush_sample(thread_act_t thread, uintptr_t *frames, int max, const hush_cell_t *still, uint64_t expect);

// The walk alone, from a frame pointer, so a test can hand it a bad one. Writes at most `max` return addresses, answers how many.
int hush_walk(uintptr_t fp, uintptr_t *frames, int max);

// A one-shot kernel timer, so a watch thread can sleep with no wakeups until a deadline passes.
int hush_timer_make(void);                         // a kqueue descriptor, -1 when it could not be made
void hush_timer_arm(int timer, uint64_t deadline); // mach_absolute_time ticks; replaces any earlier deadline
void hush_timer_cancel(int timer);                 // no deadline pending afterwards; safe when none is pending
int hush_timer_wait(int timer);                    // blocks until a deadline passes; 1 when it fired, 0 on an error or a closed descriptor

#endif
