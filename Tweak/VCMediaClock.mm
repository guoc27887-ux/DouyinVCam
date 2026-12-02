#include "VCMediaClock.h"
#include <atomic>

static std::atomic<double> gStartUptime{0};
static std::atomic<uint64_t> gGeneration{1};

double VCMediaClockStartUptime(void) { return gStartUptime.load(std::memory_order_acquire); }
uint64_t VCMediaClockGeneration(void) { return gGeneration.load(std::memory_order_acquire); }
void VCMediaClockStartIfNeeded(double uptime) {
    if (uptime <= 0) return;
    double expected = 0;
    gStartUptime.compare_exchange_strong(expected, uptime, std::memory_order_release, std::memory_order_relaxed);
}
void VCMediaClockReset(void) {
    gStartUptime.store(0, std::memory_order_release);
    gGeneration.fetch_add(1, std::memory_order_acq_rel);
}
