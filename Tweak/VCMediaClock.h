#pragma once

#include <stdint.h>

// Monotonic uptime anchor shared by video frame selection and WeChat PCM.
// Zero means no video frame has started the current session.
double VCMediaClockStartUptime(void);
uint64_t VCMediaClockGeneration(void);
void VCMediaClockStartIfNeeded(double uptime);
void VCMediaClockReset(void);
