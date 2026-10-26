#import "LucidBz2Reader.h"
#import <bzlib.h>
#import <stdio.h>

@implementation LucidBz2Reader {
  FILE *_file;
  BZFILE *_bz;
  BOOL _done;
}

- (nullable instancetype)initWithPath:(NSString *)path {
  self = [super init];
  if (!self) return nil;
  _file = fopen(path.fileSystemRepresentation, "rb");
  if (!_file) return nil;
  int err = BZ_OK;
  _bz = BZ2_bzReadOpen(&err, _file, 0, 0, NULL, 0);
  if (!_bz || err != BZ_OK) {
    fclose(_file);
    _file = NULL;
    return nil;
  }
  return self;
}

- (NSInteger)readInto:(void *)buf length:(NSInteger)length {
  if (_done || !_bz) return 0;
  int err = BZ_OK;
  int n = BZ2_bzRead(&err, _bz, buf, (int)length);
  if (err == BZ_OK) return n;
  if (err == BZ_STREAM_END) {
    _done = YES;
    return n;
  }
  return -1;
}

- (long long)compressedPosition {
  return _file ? (long long)ftello(_file) : 0;
}

- (void)close {
  int err = BZ_OK;
  if (_bz) {
    BZ2_bzReadClose(&err, _bz);
    _bz = NULL;
  }
  if (_file) {
    fclose(_file);
    _file = NULL;
  }
}

- (void)dealloc {
  [self close];
}
@end
