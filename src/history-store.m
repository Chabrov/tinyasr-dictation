#import "history-store.h"

static NSTimeInterval const retention = 30 * 24 * 60 * 60;

@implementation HistoryStore {
    NSURL *_url;
    NSMutableArray<NSDictionary *> *_items;
}

- (instancetype)initWithURL:(NSURL *)url {
    if ((self = [super init])) {
        _url = url;
        _items = [NSMutableArray array];
        NSData *data = [NSData dataWithContentsOfURL:url];
        id value = data ? [NSJSONSerialization JSONObjectWithData:data options:0 error:NULL] : nil;
        if ([value isKindOfClass:NSArray.class]) {
            for (id item in value) {
                if (![item isKindOfClass:NSDictionary.class]) continue;
                if (![item[@"id"] isKindOfClass:NSString.class] ||
                    ![item[@"time"] isKindOfClass:NSNumber.class] ||
                    ![item[@"text"] isKindOfClass:NSString.class]) continue;
                [_items addObject:@{@"id":item[@"id"], @"time":item[@"time"], @"text":item[@"text"]}];
            }
        }
        [_items sortUsingComparator:^NSComparisonResult(NSDictionary *a, NSDictionary *b) {
            return [b[@"time"] compare:a[@"time"]];
        }];
        [self pruneAtDate:NSDate.date error:NULL];
    }
    return self;
}

- (NSArray<NSDictionary *> *)entries { return [_items copy]; }

- (BOOL)save:(NSError **)error {
    NSFileManager *fm = NSFileManager.defaultManager;
    NSURL *directory = _url.URLByDeletingLastPathComponent;
    if (![fm createDirectoryAtURL:directory withIntermediateDirectories:YES
        attributes:@{NSFilePosixPermissions:@0700} error:error]) return NO;
    NSData *data = [NSJSONSerialization dataWithJSONObject:_items options:0 error:error];
    if (!data || ![data writeToURL:_url options:NSDataWritingAtomic error:error]) return NO;
    [fm setAttributes:@{NSFilePosixPermissions:@0600} ofItemAtPath:_url.path error:NULL];
    return YES;
}

- (BOOL)pruneAtDate:(NSDate *)date error:(NSError **)error {
    NSUInteger before = _items.count;
    NSTimeInterval cutoff = date.timeIntervalSince1970 - retention;
    NSIndexSet *expired = [_items indexesOfObjectsPassingTest:^BOOL(NSDictionary *item, NSUInteger index, BOOL *stop) {
        (void)index; (void)stop;
        return [item[@"time"] doubleValue] < cutoff;
    }];
    [_items removeObjectsAtIndexes:expired];
    return before == _items.count || [self save:error];
}

- (BOOL)addText:(NSString *)text atDate:(NSDate *)date error:(NSError **)error {
    if (!text.length) return YES;
    [self pruneAtDate:date error:NULL];
    [_items insertObject:@{@"id":NSUUID.UUID.UUIDString, @"time":@(date.timeIntervalSince1970), @"text":text} atIndex:0];
    return [self save:error];
}

- (NSArray<NSDictionary *> *)search:(NSString *)query {
    NSString *term = [query stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    if (!term.length) return self.entries;
    NSPredicate *predicate = [NSPredicate predicateWithBlock:^BOOL(NSDictionary *item, NSDictionary *bindings) {
        (void)bindings;
        return [item[@"text"] rangeOfString:term options:NSCaseInsensitiveSearch|NSDiacriticInsensitiveSearch].location != NSNotFound;
    }];
    return [_items filteredArrayUsingPredicate:predicate];
}

- (BOOL)clear:(NSError **)error {
    [_items removeAllObjects];
    if (![NSFileManager.defaultManager fileExistsAtPath:_url.path]) return YES;
    return [NSFileManager.defaultManager removeItemAtURL:_url error:error];
}
@end
