/* Minimal os_support.h for the vendored RNNoise v0.2 sources.
 *
 * Upstream rnnoise does not ship celt's os_support.h even though vec.h and
 * vec_neon.h include it. Only the macros below are referenced by those
 * headers (OPUS_INLINE, OPUS_CLEAR). Original os_support.h is part of Opus
 * (BSD-3-Clause, Xiph.Org Foundation). */
#ifndef OS_SUPPORT_H
#define OS_SUPPORT_H

#include <string.h>

#ifndef OPUS_INLINE
#define OPUS_INLINE inline
#endif

#define OPUS_CLEAR(dst, n) memset((dst), 0, (n) * sizeof(*(dst)))

#endif /* OS_SUPPORT_H */
