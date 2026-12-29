#import <Foundation/Foundation.h>

// Одна строка: распознанное → нужное написание. Порядок задаётся длиной
// исходной фразы, затем порядком строк; повторные подстановки не выполняются.
FOUNDATION_EXPORT NSArray<NSDictionary<NSString *, NSString *> *> *ParseReplacements(NSString *source, NSString **error);
FOUNDATION_EXPORT NSString *ApplyReplacements(NSString *text, NSArray<NSDictionary<NSString *, NSString *> *> *rules);
FOUNDATION_EXPORT NSString *ApplyReplacementsToSRT(NSString *text, NSArray<NSDictionary<NSString *, NSString *> *> *rules);
