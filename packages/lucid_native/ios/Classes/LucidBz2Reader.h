#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// Streaming bzip2 reader over the libbz2 that ships with iOS. Reads in small
/// chunks, never the whole archive.
@interface LucidBz2Reader : NSObject
- (nullable instancetype)initWithPath:(NSString *)path;
/// Decompressed bytes written to buf: > 0 data, 0 at the end, < 0 on error.
- (NSInteger)readInto:(void *)buf length:(NSInteger)length;
/// Compressed bytes consumed from the file so far (for the progress bar).
@property(nonatomic, readonly) long long compressedPosition;
- (void)close;
@end

NS_ASSUME_NONNULL_END
