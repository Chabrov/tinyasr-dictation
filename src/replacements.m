#import "replacements.h"

NSArray<NSDictionary<NSString *, NSString *> *> *ParseReplacements(NSString *source, NSString **error) {
    NSMutableArray *rules = [NSMutableArray array];
    NSMutableSet *seen = [NSMutableSet set];
    NSCharacterSet *space = NSCharacterSet.whitespaceAndNewlineCharacterSet;
    NSArray *lines = [(source ?: @"") componentsSeparatedByCharactersInSet:NSCharacterSet.newlineCharacterSet];
    for (NSUInteger i = 0; i < lines.count; i++) {
        NSString *line = [lines[i] stringByTrimmingCharactersInSet:space];
        if (!line.length) continue;
        NSRange separator = NSMakeRange(NSNotFound, 0);
        for (NSString *candidate in @[@"→", @"->", @"="]) {
            NSRange found = [line rangeOfString:candidate];
            if (found.location != NSNotFound &&
                (separator.location == NSNotFound || found.location < separator.location))
                separator = found;
        }
        if (separator.location == NSNotFound) {
            if (error) *error = [NSString stringWithFormat:@"Строка %lu: укажите пару через =, → или ->.", (unsigned long)i + 1];
            return nil;
        }
        NSString *from = [[line substringToIndex:separator.location] stringByTrimmingCharactersInSet:space];
        NSString *to = [[line substringFromIndex:NSMaxRange(separator)] stringByTrimmingCharactersInSet:space];
        if (!from.length || !to.length) {
            if (error) *error = [NSString stringWithFormat:@"Строка %lu: обе части пары должны быть заполнены.", (unsigned long)i + 1];
            return nil;
        }
        NSString *key = from.lowercaseString;
        if ([seen containsObject:key]) {
            if (error) *error = [NSString stringWithFormat:@"Строка %lu: повторяющееся распознанное слово.", (unsigned long)i + 1];
            return nil;
        }
        [seen addObject:key];
        [rules addObject:@{@"from":from, @"to":to}];
    }
    return rules;
}

NSString *ApplyReplacements(NSString *text, NSArray<NSDictionary<NSString *, NSString *> *> *rules) {
    if (!text.length || !rules.count) return text ?: @"";
    NSArray *ordered = [rules sortedArrayUsingComparator:^NSComparisonResult(NSDictionary *a, NSDictionary *b) {
        if ([a[@"from"] length] > [b[@"from"] length]) return NSOrderedAscending;
        if ([a[@"from"] length] < [b[@"from"] length]) return NSOrderedDescending;
        return NSOrderedSame;
    }];
    NSMutableArray *patterns = [NSMutableArray array];
    for (NSDictionary *rule in ordered)
        [patterns addObject:[NSRegularExpression escapedPatternForString:rule[@"from"]]];
    NSString *pattern = [NSString stringWithFormat:@"(?<![\\p{L}\\p{N}_])(?:%@)(?![\\p{L}\\p{N}_])", [patterns componentsJoinedByString:@"|"]];
    NSRegularExpression *regex = [NSRegularExpression regularExpressionWithPattern:pattern
        options:NSRegularExpressionCaseInsensitive error:NULL];
    if (!regex) return text;
    NSArray<NSTextCheckingResult *> *matches = [regex matchesInString:text options:0 range:NSMakeRange(0, text.length)];
    NSMutableString *result = [NSMutableString string];
    NSUInteger position = 0;
    for (NSTextCheckingResult *match in matches) {
        [result appendString:[text substringWithRange:NSMakeRange(position, match.range.location - position)]];
        NSString *found = [text substringWithRange:match.range];
        for (NSDictionary *rule in ordered) {
            if ([found compare:rule[@"from"] options:NSCaseInsensitiveSearch] == NSOrderedSame) {
                [result appendString:rule[@"to"]];
                break;
            }
        }
        position = NSMaxRange(match.range);
    }
    [result appendString:[text substringFromIndex:position]];
    return result;
}

NSString *ApplyReplacementsToSRT(NSString *text, NSArray<NSDictionary<NSString *, NSString *> *> *rules) {
    if (!text.length || !rules.count) return text ?: @"";
    NSMutableArray *lines = [NSMutableArray array];
    NSCharacterSet *digits = NSCharacterSet.decimalDigitCharacterSet;
    for (NSString *line in [text componentsSeparatedByString:@"\n"]) {
        NSString *trimmed = [line stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
        BOOL index = trimmed.length && ![[trimmed stringByTrimmingCharactersInSet:digits] length];
        [lines addObject:(index || [line containsString:@" --> "]) ? line : ApplyReplacements(line, rules)];
    }
    return [lines componentsJoinedByString:@"\n"];
}
