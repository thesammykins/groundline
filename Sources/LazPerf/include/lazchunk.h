// The two things a LAZ file needs laz-perf for: where its chunks are, and what is in one. Both check every read, because a download can be damaged.
#ifndef LAZCHUNK_H
#define LAZCHUNK_H

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct {
    /// From the start of the file.
    uint64_t offset;
    uint32_t points;
} laz_chunk;

/// How many chunks the file has, after filling in as many as there is room for. Negative when the table can't be read.
long laz_chunks(const uint8_t *file, size_t size, uint64_t point_offset, uint32_t chunk_size, uint64_t points, laz_chunk *chunks, size_t room);

/// Unpacks one chunk into `points` records, each `record` bytes long. False when it is damaged.
int laz_unpack(const uint8_t *chunk, size_t size, int format, int extra_bytes, uint32_t points, size_t record, uint8_t *out);

#ifdef __cplusplus
}
#endif

#endif
