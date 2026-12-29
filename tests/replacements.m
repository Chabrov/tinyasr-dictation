#import <Foundation/Foundation.h>
#import "replacements.h"

static void check(NSString *actual, NSString *expected) {
    if (![actual isEqualToString:expected]) {
        NSLog(@"Ожидалось: %@; получено: %@", expected, actual);
        abort();
    }
}

int main(void) {
    @autoreleasepool {
        NSString *error = nil;
        NSArray *rules = ParseReplacements(@"постгря → PostgreSQL\nпостгря сервер → PostgreSQL Server\nрегбиз → RegBiz\nPostgreSQL → БД", &error);
        if (!rules || error) abort();
        check(ApplyReplacements(@"ПОСТГРЯ сервер, регбиз и постгря; суперпостгря, постгря_1.", rules),
              @"PostgreSQL Server, RegBiz и PostgreSQL; суперпостгря, постгря_1.");
        check(ApplyReplacements(@"постгря", rules), @"PostgreSQL");
        check(ApplyReplacementsToSRT(@"1\n00:00:01,000 --> 00:00:02,000\nпостгря\n", rules),
              @"1\n00:00:01,000 --> 00:00:02,000\nPostgreSQL\n");
        NSArray *easy = ParseReplacements(@"привет = ТЕСТ_ЗАМЕНЫ\nрегбиз -> RegBiz", &error);
        if (!easy || error) abort();
        check(ApplyReplacements(@"Привет, регбиз.", easy), @"ТЕСТ_ЗАМЕНЫ, RegBiz.");
        if (ParseReplacements(@"постгря → А\nПОСТГРЯ → Б", &error) || !error.length) abort();
        error = nil;
        if (ParseReplacements(@"неверная строка", &error) || !error.length) abort();
        NSLog(@"Словарь замен проверен.");
    }
}
