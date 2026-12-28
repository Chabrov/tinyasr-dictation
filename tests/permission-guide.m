#import <ApplicationServices/ApplicationServices.h>

// Подменяем только проверку доступа. Системные разрешения не меняются.
static Boolean testTrusted = 0;
#define AXIsProcessTrusted() testTrusted
#define main tinyasr_original_main
#include "../src/main.m"
#undef main

int main(void) {
    @autoreleasepool {
        [NSApplication sharedApplication];
        [NSApp setActivationPolicy:NSApplicationActivationPolicyProhibited];
        Dictation *app = [Dictation new];
        NSTextField *label = [NSTextField labelWithString:@""];
        NSTextField *guide = [NSTextField wrappingLabelWithString:@""];
        [app setValue:label forKey:@"permissionsLabel"];
        [app setValue:guide forKey:@"permissionGuide"];
        [app refreshPermissionsLabel];
        if (![guide.stringValue containsString:@"Нажмите"]) return 1;
        [app startPermissionMonitoring];
        testTrusted = 1;
        [[NSRunLoop mainRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:1.3]];
        if (![guide.stringValue containsString:@"разрешён"]) return 2;
        if (![label.stringValue containsString:@"разрешена"]) return 3;
        [app stopPermissionMonitoring];
        testTrusted = 0;
        [[NSRunLoop mainRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:1.2]];
        if (![guide.stringValue containsString:@"разрешён"]) return 4;
        puts("Подсказка и автоматическое обновление статуса проверены.");
    }
    return 0;
}
