#import <Foundation/Foundation.h>
#import "history-store.h"

int main(void) {
    @autoreleasepool {
        NSURL *directory = [NSURL fileURLWithPath:[NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString] isDirectory:YES];
        NSURL *file = [directory URLByAppendingPathComponent:@"history.json"];
        NSDate *now = NSDate.date;
        NSError *error = nil;
        HistoryStore *store = [[HistoryStore alloc] initWithURL:file];
        if (![store addText:@"Привет, PostgreSQL" atDate:[now dateByAddingTimeInterval:-60] error:&error]) abort();
        if (![store addText:@"Регбиз" atDate:now error:&error]) abort();
        if (store.entries.count != 2 || [store search:@"постгрес"].count != 0 || [store search:@"ПРИВЕТ"].count != 1) abort();
        HistoryStore *restored = [[HistoryStore alloc] initWithURL:file];
        if (restored.entries.count != 2 || ![restored.entries[0][@"text"] isEqualToString:@"Регбиз"]) abort();
        if (![restored pruneAtDate:[now dateByAddingTimeInterval:31*24*60*60] error:&error] || restored.entries.count != 0) abort();
        if (![restored addText:@"Очистить" atDate:now error:&error] || ![restored clear:&error]) abort();
        if ([NSFileManager.defaultManager fileExistsAtPath:file.path] || restored.entries.count) abort();
        [NSFileManager.defaultManager removeItemAtURL:directory error:NULL];
        puts("История: сохранение, поиск, срок хранения и очистка проверены.");
    }
}
