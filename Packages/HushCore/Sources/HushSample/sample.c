#include "HushSample.h"

#include <mach/mach.h>
#include <mach/mach_vm.h>
#include <pthread.h>

// macOS arm64 user addresses stay below 1 << 47 (MACH_VM_MAX_ADDRESS), so higher bits are pointer auth or Swift's async frame flag.
#define HUSH_ADDRESS_MASK ((uintptr_t)0x00007FFFFFFFFFFFULL)

static int hush_read_record(uintptr_t fp, uintptr_t record[2]) {
    mach_vm_size_t size = 0;
    kern_return_t kr = mach_vm_read_overwrite(mach_task_self(), fp, sizeof(uintptr_t) * 2, (mach_vm_address_t)record, &size);
    return kr == KERN_SUCCESS && size == sizeof(uintptr_t) * 2;
}

int hush_walk(uintptr_t fp, uintptr_t *frames, int max) {
    if (frames == NULL || max <= 0) {
        return 0;
    }
    int count = 0;
    uintptr_t previous = 0;
    fp &= HUSH_ADDRESS_MASK;
    while (count < max && fp != 0 && (fp & 15) == 0 && fp > previous) {
        uintptr_t record[2];
        if (!hush_read_record(fp, record)) {
            break;
        }
        uintptr_t address = record[1] & HUSH_ADDRESS_MASK;
        if (address == 0) {
            break;
        }
        frames[count++] = address;
        previous = fp;
        fp = record[0] & HUSH_ADDRESS_MASK;
    }
    return count;
}

static hush_run_state_t hush_state(integer_t run_state) {
    switch (run_state) {
    case TH_STATE_RUNNING:
        return HUSH_RUN_RUNNING;
    case TH_STATE_WAITING:
    case TH_STATE_UNINTERRUPTIBLE:
        return HUSH_RUN_WAITING;
    default:
        return HUSH_RUN_OTHER;
    }
}

#if defined(__arm64__)
static int hush_read_suspended(thread_act_t thread, uintptr_t *frames, int max, const hush_cell_t *still, uint64_t expect) {
    if (still != NULL && hush_cell_load(still) != expect) {
        return -1;
    }
    arm_thread_state64_t state;
    mach_msg_type_number_t state_count = ARM_THREAD_STATE64_COUNT;
    if (thread_get_state(thread, ARM_THREAD_STATE64, (thread_state_t)&state, &state_count) != KERN_SUCCESS) {
        return 0;
    }
#if __DARWIN_OPAQUE_ARM_THREAD_STATE64
    // arm64e makes these fields opaque and its accessor macros authenticate them, which can trap, so take the raw bits and mask them.
    uintptr_t pc = (uintptr_t)state.__opaque_pc, lr = (uintptr_t)state.__opaque_lr, fp = (uintptr_t)state.__opaque_fp;
#else
    uintptr_t pc = state.__pc, lr = state.__lr, fp = state.__fp;
#endif
    int count = 0;
    frames[count++] = pc & HUSH_ADDRESS_MASK;
    if (count < max && (lr & HUSH_ADDRESS_MASK) != 0) {
        frames[count++] = lr & HUSH_ADDRESS_MASK;
    }
    return count + hush_walk(fp, frames + count, max - count);
}
#endif

hush_sample_t hush_sample(thread_act_t thread, uintptr_t *frames, int max, const hush_cell_t *still, uint64_t expect) {
    hush_sample_t result = {0, HUSH_RUN_OTHER, 0};
    thread_basic_info_data_t info;
    mach_msg_type_number_t info_count = THREAD_BASIC_INFO_COUNT;
    if (thread_info(thread, THREAD_BASIC_INFO, (thread_info_t)&info, &info_count) == KERN_SUCCESS) {
        result.state = hush_state(info.run_state);
        result.cpu_ns = ((uint64_t)info.user_time.seconds + (uint64_t)info.system_time.seconds) * NSEC_PER_SEC +
                        ((uint64_t)info.user_time.microseconds + (uint64_t)info.system_time.microseconds) * NSEC_PER_USEC;
    }
#if defined(__arm64__)
    if (frames == NULL || max <= 0 || thread == MACH_PORT_NULL || thread == pthread_mach_thread_np(pthread_self())) {
        return result;
    }
    // A suspended thread can hold any lock, malloc's too, so only Mach calls run until the resume.
    if (thread_suspend(thread) != KERN_SUCCESS) {
        return result;
    }
    result.count = hush_read_suspended(thread, frames, max, still, expect);
    thread_resume(thread);
#else
    (void)frames;
    (void)max;
    (void)still;
    (void)expect;
#endif
    return result;
}
