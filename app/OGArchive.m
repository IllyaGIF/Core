#import "OGArchive.h"

#import <zlib.h>

enum {
    OGArchiveEndLength = 22,
    OGArchiveEntryLength = 46,
    OGArchiveLocalLength = 30,
    OGArchiveCommentLimit = 65535,
    OGArchiveFileLimit = 16 * 1024 * 1024,
    OGArchiveTotalLimit = 48 * 1024 * 1024,
    OGArchiveCountLimit = 2000,
    OGArchiveStored = 0,
    OGArchiveDeflated = 8
};

static uint32_t OGArchiveRead(const uint8_t *bytes, size_t count)
{
    uint32_t value = 0;
    while (count-- != 0)
        value = value << 8 | bytes[count];
    return value;
}

@implementation OGArchive

+ (BOOL)isArchive:(NSData *)data
{
    return data.length > OGArchiveEndLength && memcmp(data.bytes, "PK\x03\x04", 4) == 0;
}

+ (const uint8_t *)directoryEndIn:(NSData *)data
{
    const uint8_t *bytes = data.bytes;
    NSUInteger oldest = data.length > OGArchiveEndLength + OGArchiveCommentLimit ? data.length - OGArchiveEndLength - OGArchiveCommentLimit : 0;
    for (NSUInteger offset = data.length - OGArchiveEndLength + 1; offset > oldest; offset--)
    {
        if (memcmp(bytes + offset - 1, "PK\x05\x06", 4) == 0)
            return bytes + offset - 1;
    }
    return NULL;
}

+ (NSData *)inflate:(const uint8_t *)bytes length:(uint32_t)length size:(uint32_t)size
{
    NSMutableData *file = [NSMutableData dataWithLength:size];
    z_stream stream;
    memset(&stream, 0, sizeof(stream));
    if (file == nil || inflateInit2(&stream, -MAX_WBITS) != Z_OK)
        return nil;
    stream.next_in = (Bytef *)bytes;
    stream.avail_in = length;
    stream.next_out = file.mutableBytes;
    stream.avail_out = size;
    int result = inflate(&stream, Z_FINISH);
    BOOL complete = result == Z_STREAM_END && stream.avail_out == 0;
    inflateEnd(&stream);
    return complete ? file : nil;
}

+ (NSData *)fileInArchive:(NSData *)data entry:(const uint8_t *)entry
{
    const uint8_t *bytes = data.bytes;
    uint32_t method = OGArchiveRead(entry + 10, 2), length = OGArchiveRead(entry + 20, 4), size = OGArchiveRead(entry + 24, 4), offset = OGArchiveRead(entry + 42, 4);
    BOOL locked = (OGArchiveRead(entry + 8, 2) & 1) != 0;
    if (locked || size == 0 || size > OGArchiveFileLimit || (uint64_t)offset + OGArchiveLocalLength > data.length || memcmp(bytes + offset, "PK\x03\x04", 4) != 0)
        return nil;
    uint64_t start = (uint64_t)offset + OGArchiveLocalLength + OGArchiveRead(bytes + offset + 26, 2) + OGArchiveRead(bytes + offset + 28, 2);
    if (start + length > data.length)
        return nil;
    NSData *file = method == OGArchiveStored && length == size ? [data subdataWithRange:NSMakeRange((NSUInteger)start, length)] : method == OGArchiveDeflated ? [self inflate:bytes + start length:length size:size] : nil;
    return file != nil && crc32(crc32(0, Z_NULL, 0), file.bytes, (uInt)file.length) == OGArchiveRead(entry + 16, 4) ? file : nil;
}

+ (NSDictionary *)filesInArchive:(NSData *)data
{
    const uint8_t *end = [self isArchive:data] ? [self directoryEndIn:data] : NULL;
    if (end == NULL)
        return nil;
    const uint8_t *bytes = data.bytes;
    NSMutableDictionary *files = [NSMutableDictionary dictionary];
    uint64_t offset = OGArchiveRead(end + 16, 4);
    uint32_t count = MIN(OGArchiveRead(end + 10, 2), (uint32_t)OGArchiveCountLimit);
    uint64_t total = 0;
    for (uint32_t index = 0; index < count && offset + OGArchiveEntryLength <= data.length; index++)
    {
        const uint8_t *entry = bytes + offset;
        uint32_t nameLength = OGArchiveRead(entry + 28, 2);
        uint64_t next = offset + OGArchiveEntryLength + nameLength + OGArchiveRead(entry + 30, 2) + OGArchiveRead(entry + 32, 2);
        if (memcmp(entry, "PK\x01\x02", 4) != 0 || offset + OGArchiveEntryLength + nameLength > data.length)
            break;
        total += OGArchiveRead(entry + 24, 4);
        if (total > OGArchiveTotalLimit)
            break;
        NSString *name = [[NSString alloc] initWithBytes:entry + OGArchiveEntryLength length:nameLength encoding:NSUTF8StringEncoding];
        NSData *file = name.length == 0 ? nil : [self fileInArchive:data entry:entry];
        if (file != nil)
            files[name] = file;
        offset = next;
    }
    return files;
}

@end
