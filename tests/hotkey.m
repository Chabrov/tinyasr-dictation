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

        NSURL *directory = [NSURL fileURLWithPath:[NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString] isDirectory:YES];
        HistoryStore *store = [[HistoryStore alloc] initWithURL:[directory URLByAppendingPathComponent:@"history.json"]];
        if (![store addText:@"Привет, история" atDate:NSDate.date error:NULL]) return 7;
        Dictation *historyApp = [Dictation new];
        [historyApp setValue:prefs forKey:@"prefs"];
        [historyApp setValue:store forKey:@"history"];
        [historyApp openHistory:nil];
        NSRunningApplication *newTarget = NSRunningApplication.currentApplication;
        [historyApp setValue:newTarget forKey:@"lastExternalApp"];
        if ([historyApp historyReplayTarget] != newTarget) return 13;
        NSTableView *table = [historyApp valueForKey:@"historyTable"];
        NSButton *saving = [historyApp valueForKey:@"historySaveCheck"];
        NSSearchField *search = [historyApp valueForKey:@"historySearch"];
        if (table.numberOfRows != 1 || saving.state != NSControlStateValueOff) return 8;
        search.stringValue = @"несуществующее слово";
        [historyApp controlTextDidChange:[NSNotification notificationWithName:NSControlTextDidChangeNotification object:search]];
        if (table.numberOfRows != 0) return 9;
        search.stringValue = @"ПРИВЕТ";
        [historyApp controlTextDidChange:[NSNotification notificationWithName:NSControlTextDidChangeNotification object:search]];
        if (table.numberOfRows != 1) return 10;
        [[historyApp valueForKey:@"historyWindow"] close];

        Dictation *record = [Dictation new];
        [record setValue:prefs forKey:@"prefs"];
        [record setValue:store forKey:@"history"];
        [record setValue:ParseReplacements(@"привет = Здравствуйте", NULL) forKey:@"activeRules"];
        [record setValue:@YES forKey:@"inputInterrupted"];
        [record deliver:@"Привет"];
        if (store.entries.count != 1) return 11; // По умолчанию запись истории выключена.
        [prefs setBool:YES forKey:@"HistoryEnabled"];
        [record setValue:@YES forKey:@"inputInterrupted"];
        [record deliver:@"Привет"];
        if (store.entries.count != 2 || ![store.entries[0][@"text"] isEqualToString:@"Здравствуйте"]) return 12;
        [prefs removePersistentDomainForName:@"local.tinyasr.hotkey-test"];
        [NSFileManager.defaultManager removeItemAtURL:directory error:NULL];
        puts("Окно истории, поиск и сохранение готовой диктовки проверены.");
    }
}
