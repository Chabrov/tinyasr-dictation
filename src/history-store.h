#import <Foundation/Foundation.h>

@interface HistoryStore : NSObject
@property (nonatomic, readonly) NSArray<NSDictionary *> *entries;
- (instancetype)initWithURL:(NSURL *)url;
- (BOOL)addText:(NSString *)text atDate:(NSDate *)date error:(NSError **)error;
- (BOOL)pruneAtDate:(NSDate *)date error:(NSError **)error;
- (NSArray<NSDictionary *> *)search:(NSString *)query;
- (BOOL)clear:(NSError **)error;
@end
