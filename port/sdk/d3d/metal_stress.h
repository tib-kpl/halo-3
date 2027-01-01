#pragma once
// Only compiled into dedicated benchmark builds. No global clock or power changes.
#include <mach/mach.h>
#include <mach/mach_time.h>
#include <cmath>
#include <cstdlib>

namespace h3metal {
struct Stress {
    double cpu_scale = 1, gpu_scale = 1;
    unsigned budget_mib = 0;
    unsigned frame = 0;
    uint64_t cpu_last = 0;
    id<MTLCommandBuffer> previous = nil;
    mach_timebase_info_data_t timebase = {};

    [[noreturn]] static void fail(const char *message)
    {
        port_write_error(message);
        std::_Exit(1);
    }

    explicit Stress(const char *limits)
    {
        char extra;
        if (sscanf(limits, "%lf,%lf,%u%c", &cpu_scale, &gpu_scale, &budget_mib, &extra) != 3 ||
            !(cpu_scale >= 1 && cpu_scale <= 10 && gpu_scale >= 1 && gpu_scale <= 10) ||
            !budget_mib || budget_mib > 65536)
            fail("Metal stress expects CPU multiplier,GPU multiplier,budget in MiB\n");
        mach_timebase_info(&timebase);
        char line[128];
        snprintf(line, sizeof(line), "Metal stress CPU %.3f GPU %.3f budget %u MiB\n",
                 cpu_scale, gpu_scale, budget_mib);
        port_write_error(line);
    }

    void memory(Metal &m)
    {
        task_vm_info_data_t vm = {};
        mach_msg_type_number_t count = TASK_VM_INFO_COUNT;
        if (task_info(mach_task_self(), TASK_VM_INFO, (task_info_t)&vm, &count) != KERN_SUCCESS ||
            count < TASK_VM_INFO_REV3_COUNT || vm.ledger_phys_footprint_peak <= 0)
            fail("Metal stress missing physical footprint\n");
        const uint64_t peak = vm.ledger_phys_footprint_peak, allocated = m.device.currentAllocatedSize;
        char line[128];
        snprintf(line, sizeof(line), "Metal stress peak %llu allocated %llu\n", peak, allocated);
        port_write_error(line);
        // Unified allocations can overlap the footprint. Never sum the two.
        const uint64_t limit = uint64_t(budget_mib) << 20;
        if (peak > limit || allocated > limit) fail("Metal stress memory budget exceeded\n");
    }

    void pace(Metal &m)
    {
        if (frame % 30 == 0) memory(m);
        const uint64_t cpu_now = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID);
        if (previous) {
            if (cpu_now <= cpu_last) fail("Metal stress invalid render thread clock\n");
            // Scale CPU work only. Never charge for drawable, fence or limiter sleeps.
            const double cpu = double(cpu_now - cpu_last) * 1e-9;
            const double cpu_ready = CACurrentMediaTime() + (cpu_scale - 1) * cpu;
            // While frame N renders, the CPU records N+1. Before submitting N+1
            // reserve the extra GPU time for N. Keep the two budgets concurrent.
            [previous waitUntilCompleted];
            const double start = previous.GPUStartTime, end = previous.GPUEndTime;
            if (previous.error || !(end > start && start > 0 && end <= CACurrentMediaTime() + 0.001))
                fail("Metal stress invalid GPU timestamp\n");
            const double gpu = end - start;
            const double gpu_ready = end + (gpu_scale - 1) * gpu;
            const double delay = fmax(cpu_ready, gpu_ready) - CACurrentMediaTime();
            if (delay > 0)
                mach_wait_until(mach_absolute_time() + uint64_t(delay * 1e9 * timebase.denom / timebase.numer));
            char line[192];
            snprintf(line, sizeof(line), "Metal stress frame %u submit %.6f cpu %.4f gpu %.4f ready %.6f aa %u\n",
                     frame, CACurrentMediaTime(), cpu * 1000, gpu * 1000, gpu_ready, m.frame_aa);
            port_write_error(line);
        }
        previous = m.commands;
        ++frame;
        cpu_last = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID);
    }
};
}
