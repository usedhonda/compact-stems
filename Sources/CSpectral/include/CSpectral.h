#ifndef CSPECTRAL_H
#define CSPECTRAL_H
#include <stddef.h>
#include <stdint.h>

int csAnalyze(const float *, int, float *);
int csSynthesize(const float *, const uint16_t *, size_t, size_t, const uint16_t *, size_t, size_t, int,
                 int, int, int, float *, int);
int csFinishResidual(const float *, int, float *);
#endif
