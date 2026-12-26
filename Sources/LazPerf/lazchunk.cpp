#include "include/lazchunk.h"

#include "lazperf/lazperf.hpp"
#include "lazperf/decoder.hpp"
#include "lazperf/decompressor.hpp"
#include "lazperf/excepts.hpp"
#include "lazperf/streams.hpp"

#include <cstring>

namespace {

struct bytes {
    const uint8_t *at, *end;

    void take(unsigned char *out, size_t count) {
        if (count > size_t(end - at)) throw lazperf::error("The file ends too soon");
        std::memcpy(out, at, count);
        at += count;
    }
};

template <typename T> T little(const uint8_t *at) {
    T value;
    std::memcpy(&value, at, sizeof value);
    return value;
}

}

long laz_chunks(const uint8_t *file, size_t size, uint64_t point_offset, uint32_t chunk_size, uint64_t points, laz_chunk *chunks, size_t room) {
    if (point_offset > size || size - point_offset < 8 || chunk_size == 0) return -1;
    int64_t table = little<int64_t>(file + point_offset);
    // A writer that couldn't go back to fill this in puts it at the very end.
    if (table == -1) table = little<int64_t>(file + size - 8);
    if (table < 0 || uint64_t(table) > size || size - uint64_t(table) < 8 || little<uint32_t>(file + table) != 0) return -1;
    const uint32_t count = little<uint32_t>(file + table + 4);
    try {
        bytes source { file + table + 8, file + size };
        lazperf::InCbStream stream([&](unsigned char *out, size_t wanted) { source.take(out, wanted); });
        lazperf::decoders::arithmetic<lazperf::InCbStream> decoder(stream);
        lazperf::decompressors::integer number(32, 2);
        decoder.readInitBytes();
        number.init();
        const bool varies = chunk_size == UINT32_MAX;
        uint32_t last_points = 0, last_length = 0;
        uint64_t offset = point_offset + 8, left = points;
        for (uint32_t index = 0; index < count; index++) {
            uint32_t here = varies ? number.decompress(decoder, last_points, 0) : uint32_t(left < chunk_size ? left : chunk_size);
            last_points = here;
            last_length = number.decompress(decoder, last_length, 1);
            if (here > left || last_length > size || offset > size - last_length) return -1;
            left -= here;
            if (index < room) chunks[index] = { offset, here };
            offset += last_length;
        }
        return left == 0 ? long(count) : -1;
    } catch (...) {
        return -1;
    }
}

int laz_unpack(const uint8_t *chunk, size_t size, int format, int extra_bytes, uint32_t points, size_t record, uint8_t *out) {
    try {
        bytes source { chunk, chunk + size };
        auto unpacker = lazperf::build_las_decompressor([&](unsigned char *to, size_t wanted) { source.take(to, wanted); }, format, size_t(extra_bytes));
        if (!unpacker) return 0;
        for (uint32_t index = 0; index < points; index++) unpacker->decompress(reinterpret_cast<char *>(out + index * record));
        return 1;
    } catch (...) {
        return 0;
    }
}
