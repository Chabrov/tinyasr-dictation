#define main tinyasr_original_main
#include "../src/main.m"
#undef main

int main(void) {
    @autoreleasepool {
        [NSApplication sharedApplication];
        Dictation *app = [Dictation new];
        NSUserDefaults *prefs = [[NSUserDefaults alloc] initWithSuiteName:@"local.tinyasr.hotkey-test"];
        [prefs setObject:@"hold" forKey:@"HotkeyMode"];
        [app setValue:prefs forKey:@"prefs"];
        [app setValue:ParseReplacements(@"привет = ТЕСТ_ЗАМЕНЫ", NULL) forKey:@"activeRules"];
        NSButton *button = [NSButton buttonWithTitle:@"Стоп" target:app action:@selector(toggle:)];
        [app setValue:button forKey:@"stopButton"];

        [app setValue:@NO forKey:@"startedByHotkey"];
        [app state:2];
        if (button.hidden) return 1;
        if (![[app displayText:@"Привет."] isEqualToString:@"ТЕСТ_ЗАМЕНЫ."]) return 5;
        [app hotkeyEvent:YES]; // Запись из меню можно остановить сочетанием.
        if ([[app valueForKey:@"state"] integerValue] != 3 || !button.hidden) return 2;

        [app setValue:@YES forKey:@"startedByHotkey"];
        [app setValue:@YES forKey:@"heldHotkey"];
        [app state:2];
        [app hotkeyEvent:YES]; // Повторное нажатие при удержании не останавливает.
        if ([[app valueForKey:@"state"] integerValue] != 2) return 3;
        [app hotkeyEvent:NO];
        if ([[app valueForKey:@"state"] integerValue] != 3 || !button.hidden) return 4;
        if (![[app displayText:@"ТЕСТ_ЗАМЕНЫ."] isEqualToString:@"ТЕСТ_ЗАМЕНЫ."]) return 6;
        [prefs removePersistentDomainForName:@"local.tinyasr.hotkey-test"];
        puts("Остановка записи из меню и при удержании проверена.");
    }
}
