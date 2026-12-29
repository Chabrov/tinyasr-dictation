#import <Cocoa/Cocoa.h>
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>
#import "file-transcription.h"
#import "replacements.h"
#import "history-store.h"
#import <AVFoundation/AVFoundation.h>
#import <ApplicationServices/ApplicationServices.h>
#import <Carbon/Carbon.h>
#import <QuartzCore/QuartzCore.h>
#import <CoreAudio/CoreAudio.h>
#import <AudioUnit/AudioUnit.h>
#import <ServiceManagement/ServiceManagement.h>
#include <stdbool.h>
#include <math.h>
#include <string.h>
#include "tinyasr.h"

static NSString *joinWords(NSArray *words) {
    NSMutableString *s = [NSMutableString string];
    for (id item in words) {
        if (![item isKindOfClass:NSDictionary.class]) continue;
        NSString *word = item[@"text"];
        if (![word isKindOfClass:NSString.class] || !word.length) continue;
        if (s.length && ![item[@"join"] boolValue]) [s appendString:@" "];
        [s appendString:word];
    }
    return s;
}
static void appendText(NSMutableString *dst, NSString *s) {
    if (!s.length) return;
    if (dst.length) [dst appendString:@" "];
    [dst appendString:s];
}
static NSArray *parseEvents(const char *json) {
    if (!json) return @[];
    id value = [NSJSONSerialization JSONObjectWithData:
        [NSData dataWithBytes:json length:strlen(json)] options:0 error:NULL];
    return [value isKindOfClass:NSArray.class] ? value : @[];
}

@interface Dictation : NSObject <NSApplicationDelegate, NSMenuDelegate, NSWindowDelegate, NSTableViewDataSource, NSTableViewDelegate, NSSearchFieldDelegate> {
    NSStatusItem *_item;
    NSMenuItem *_toggleItem, *_languageItem, *_resultItem;
    NSPanel *_hud;
    NSTextField *_heading;
    NSButton *_stopButton;
    NSView *_body;
    NSScrollView *_scroll;
    NSTextView *_preview;
    NSMenuItem *_permissionItem, *_settingsItem, *_fileItem, *_saveFileItem, *_historyItem;
    NSWindow *_fileWindow;
    NSProgressIndicator *_fileProgress;
    NSTextField *_fileStatus;
    NSString *_lastSRT, *_lastFileText, *_lastFileName;
    BOOL _inputInterrupted;
    atomic_bool _fileCancelled;
    NSWindow *_settingsWindow;
    NSWindow *_historyWindow;
    NSSearchField *_historySearch;
    NSTableView *_historyTable;
    NSButton *_historySaveCheck;
    NSTextField *_historyStatus;
    HistoryStore *_history;
    NSArray<NSDictionary *> *_historyVisible;
    NSRunningApplication *_historyTarget;
    AXUIElementRef _historyFocus;
    NSButton *_pasteCheck, *_hudCheck, *_loginCheck, *_autoStopCheck;
    NSPopUpButton *_hotkeyPopup, *_hotkeyModePopup, *_threadsPopup, *_audioPopup, *_heightPopup, *_languagePopup;
    NSTextField *_permissionsLabel, *_settingsStatus, *_permissionGuide;
    NSTimer *_permissionTimer;
    NSUserDefaults *_prefs;
    NSInteger _hotkeyChoice;
    BOOL _heldHotkey;
    BOOL _startedByHotkey;
    AVAudioEngine *_engine;
    AVAudioConverter *_converter;
    AVAudioFormat *_inputFormat, *_outputFormat;
    dispatch_queue_t _worker;
    tinyasr_models *_model;
    tinyasr_session *_session;
    NSMutableString *_committed;
    NSString *_draft, *_language, *_last;
    NSString *_lastRawPreview;
    NSArray<NSDictionary<NSString *, NSString *> *> *_activeRules;
    NSRunningApplication *_target, *_lastExternalApp;
    EventHotKeyRef _hotkey;
    EventHandlerRef _handler;
    NSInteger _state; // main queue: 0 idle, 1 preparing, 2 recording, 3 finishing
    NSUInteger _generation, _workerGeneration, _speechRevision;
    BOOL _workerAutoStop;
}
- (void)toggle:(id)sender;
- (void)hotkeyEvent:(BOOL)pressed;
@end

static OSStatus hotkeyHandler(EventHandlerCallRef next, EventRef event, void *data) {
    (void)next;
    Dictation *app = (__bridge Dictation *)data;
    BOOL pressed = GetEventKind(event) == kEventHotKeyPressed;
    dispatch_async(dispatch_get_main_queue(), ^{ [app hotkeyEvent:pressed]; });
    return noErr;
}

@implementation Dictation
- (void)applicationDidFinishLaunching:(NSNotification *)note {
    (void)note;
    NSMenu *mainMenu = [NSMenu new];
    NSMenuItem *editItem = [mainMenu addItemWithTitle:@"Правка" action:nil keyEquivalent:@""];
    NSMenu *editMenu = [NSMenu new];
    [editMenu addItemWithTitle:@"Вырезать" action:@selector(cut:) keyEquivalent:@"x"];
    [editMenu addItemWithTitle:@"Скопировать" action:@selector(copy:) keyEquivalent:@"c"];
    [editMenu addItemWithTitle:@"Вставить" action:@selector(paste:) keyEquivalent:@"v"];
    [editMenu addItemWithTitle:@"Выбрать всё" action:@selector(selectAll:) keyEquivalent:@"a"];
    editItem.submenu = editMenu;
    NSApp.mainMenu = mainMenu;
    _worker = dispatch_queue_create("local.tinyasr.recognition", DISPATCH_QUEUE_SERIAL);
    dispatch_async(_worker, ^{
        char reason[512] = {0};
        [self loadModel:reason length:sizeof(reason)];
    });
    _prefs = NSUserDefaults.standardUserDefaults;
    [_prefs registerDefaults:@{@"Language":@"ru", @"AutoPaste":@YES, @"ShowHUD":@YES,
        @"Threads":@4, @"Hotkey":@0, @"HotkeyMode":@"toggle", @"HUDHeight":@320, @"InputUID":@"", @"HistoryEnabled":@NO}];
    NSURL *support = [NSFileManager.defaultManager URLsForDirectory:NSApplicationSupportDirectory inDomains:NSUserDomainMask].firstObject;
    NSURL *historyURL = [[support URLByAppendingPathComponent:@"TinyASR Dictation" isDirectory:YES] URLByAppendingPathComponent:@"history.json"];
    _history = [[HistoryStore alloc] initWithURL:historyURL];
    _language = [_prefs stringForKey:@"Language"] ?: @"ru";
    if (![@[@"ru",@"en",@"uk"] containsObject:_language]) _language = @"ru";
    _hotkeyChoice = MAX(0,MIN(3,[_prefs integerForKey:@"Hotkey"]));
    _last = @"";
    _item = [[NSStatusBar systemStatusBar] statusItemWithLength:NSVariableStatusItemLength];
    [self updateStatusIcon:0];
    _item.button.toolTip = [@"TinyASR Dictation · " stringByAppendingString:[self hotkeyName]];
    NSMenu *menu = [[NSMenu alloc] init];
    _toggleItem = [menu addItemWithTitle:@"Начать диктовку (⌥ Space)" action:@selector(toggle:) keyEquivalent:@""];
    _toggleItem.target = self;
    _resultItem = [menu addItemWithTitle:@"Готов к записи" action:nil keyEquivalent:@""];
    [menu addItem:NSMenuItem.separatorItem];
    _languageItem = [menu addItemWithTitle:@"Язык: русский" action:nil keyEquivalent:@""];
    NSMenu *languages = [[NSMenu alloc] init];
    NSArray *names = @[@"Русский", @"English", @"Українська"];
    NSArray *codes = @[@"ru", @"en", @"uk"];
    for (NSUInteger i=0; i<names.count; i++) {
        NSMenuItem *entry = [languages addItemWithTitle:names[i] action:@selector(changeLanguage:) keyEquivalent:@""];
        entry.target = self; entry.representedObject = codes[i];
        entry.state = ([codes[i] isEqualToString:_language] ? NSControlStateValueOn : NSControlStateValueOff);
        if (entry.state == NSControlStateValueOn) _languageItem.title = [@"Язык: " stringByAppendingString:entry.title];
    }
    _languageItem.submenu = languages;
    _fileItem = [menu addItemWithTitle:@"Расшифровать аудиофайл…" action:@selector(openAudioFile:) keyEquivalent:@""];
    _fileItem.target = self;
    _saveFileItem = [menu addItemWithTitle:@"Сохранить последнюю расшифровку файла…" action:@selector(saveFile:) keyEquivalent:@""];
    _saveFileItem.target = self; _saveFileItem.enabled = NO;
    NSMenuItem *copy = [menu addItemWithTitle:@"Скопировать последний текст" action:@selector(copyLast:) keyEquivalent:@""];
    copy.target = self;
    _historyItem = [menu addItemWithTitle:@"История диктовок…" action:@selector(openHistory:) keyEquivalent:@""];
    _historyItem.target = self;
    _permissionItem = [menu addItemWithTitle:@"Разрешить автоматическую вставку…" action:@selector(requestAccessibility:) keyEquivalent:@""];
    _permissionItem.target = self;
    [self updatePermission];
    [menu addItem:NSMenuItem.separatorItem];
    _settingsItem = [menu addItemWithTitle:@"Настройки…" action:@selector(openSettings:) keyEquivalent:@","];
    _settingsItem.target = self;
    NSMenuItem *quit = [menu addItemWithTitle:@"Выйти" action:@selector(quit:) keyEquivalent:@"q"];
    quit.target = self;
    menu.autoenablesItems = NO;
    menu.delegate = self;
    _item.menu = menu;

    _hud = [[NSPanel alloc] initWithContentRect:NSMakeRect(0,0,490,132)
        styleMask:NSWindowStyleMaskBorderless|NSWindowStyleMaskNonactivatingPanel
        backing:NSBackingStoreBuffered defer:NO];
    _hud.opaque = NO;
    _hud.backgroundColor = NSColor.clearColor;
    _hud.hasShadow = YES;
    _hud.level = NSFloatingWindowLevel;
    _hud.ignoresMouseEvents = NO;
    _hud.collectionBehavior = NSWindowCollectionBehaviorCanJoinAllSpaces|NSWindowCollectionBehaviorFullScreenAuxiliary;
    _body = [[NSView alloc] initWithFrame:NSMakeRect(0,0,490,132)];
    _body.wantsLayer = YES;
    _body.layer.backgroundColor = [NSColor colorWithRed:0.09 green:0.11 blue:0.13 alpha:0.97].CGColor;
    _body.layer.cornerRadius = 19;
    _heading = [NSTextField labelWithString:@""];
    _heading.font = [NSFont systemFontOfSize:15 weight:NSFontWeightSemibold];
    _heading.textColor = [NSColor colorWithRed:0.42 green:0.91 blue:0.68 alpha:1];
    _heading.frame = NSMakeRect(20,93,450,24);
    _stopButton = [NSButton buttonWithTitle:@"Стоп" target:self action:@selector(toggle:)];
    _stopButton.frame = NSMakeRect(386,89,82,30);
    _stopButton.hidden = YES;
    _scroll = [[NSScrollView alloc] initWithFrame:NSMakeRect(20,16,450,65)];
    _scroll.drawsBackground = NO;
    _scroll.borderType = NSNoBorder;
    _scroll.hasVerticalScroller = YES;
    _scroll.hasHorizontalScroller = NO;
    _scroll.autohidesScrollers = YES;
    _scroll.scrollerStyle = NSScrollerStyleOverlay;
    _preview = [[NSTextView alloc] initWithFrame:NSMakeRect(0,0,436,65)];
    _preview.editable = NO;
    _preview.selectable = YES;
    _preview.richText = NO;
    _preview.drawsBackground = NO;
    _preview.font = [NSFont systemFontOfSize:15];
    _preview.textColor = NSColor.whiteColor;
    _preview.horizontallyResizable = NO;
    _preview.verticallyResizable = YES;
    _preview.textContainerInset = NSMakeSize(0,0);
    _preview.textContainer.lineFragmentPadding = 0;
    _preview.textContainer.widthTracksTextView = YES;
    _preview.textContainer.heightTracksTextView = NO;
    _preview.textContainer.containerSize = NSMakeSize(436,CGFLOAT_MAX);
    _preview.maxSize = NSMakeSize(436,CGFLOAT_MAX);
    _scroll.documentView = _preview;
    [_body addSubview:_heading]; [_body addSubview:_stopButton]; [_body addSubview:_scroll]; _hud.contentView = _body;

    NSRunningApplication *initial = NSWorkspace.sharedWorkspace.frontmostApplication;
    if (initial && initial.processIdentifier != NSProcessInfo.processInfo.processIdentifier) _lastExternalApp = initial;
    [[NSWorkspace sharedWorkspace].notificationCenter addObserver:self
        selector:@selector(activeAppChanged:) name:NSWorkspaceDidActivateApplicationNotification object:nil];

    EventTypeSpec specs[] = {{kEventClassKeyboard, kEventHotKeyPressed},
        {kEventClassKeyboard, kEventHotKeyReleased}};
    OSStatus install = InstallApplicationEventHandler(hotkeyHandler, 2, specs,
        (__bridge void *)self, &_handler);
    if (install != noErr || ![self registerHotkey:_hotkeyChoice])
        _resultItem.title = @"Горячая клавиша занята — используйте меню";
    [self state:0];
}

- (NSArray *)hotkeyNames { return @[@"⌥ Space", @"⌃ Space", @"⌃⌥ Space", @"⌥ D"]; }
- (NSString *)hotkeyName { return [self hotkeyNames][MAX(0, MIN(3,_hotkeyChoice))]; }
- (BOOL)registerHotkey:(NSInteger)choice {
    if (!_handler || choice < 0 || choice > 3) return NO;
    UInt32 keys[] = {kVK_Space,kVK_Space,kVK_Space,kVK_ANSI_D};
    UInt32 modifiers[] = {optionKey,controlKey,controlKey|optionKey,optionKey};
    // Register the replacement before releasing the current one.
    if (_hotkey && choice == _hotkeyChoice) return YES;
    EventHotKeyID ident = {'TASR',(UInt32)(choice+1)};
    EventHotKeyRef newKey = NULL;
    if (RegisterEventHotKey(keys[choice], modifiers[choice], ident,
        GetApplicationEventTarget(), 0, &newKey) != noErr) return NO;
    if (_hotkey) UnregisterEventHotKey(_hotkey);
    _hotkey = newKey; _hotkeyChoice = choice; _heldHotkey = NO;
    _item.button.toolTip = [@"TinyASR Dictation · " stringByAppendingString:[self hotkeyName]];
    return YES;
}
- (void)menuWillOpen:(NSMenu *)menu { [self updatePermission]; }
- (NSArray<NSDictionary *> *)inputDevices {
    AudioObjectPropertyAddress addr = {kAudioHardwarePropertyDevices,kAudioObjectPropertyScopeGlobal,kAudioObjectPropertyElementMain};
    UInt32 size = 0;
    if (AudioObjectGetPropertyDataSize(kAudioObjectSystemObject,&addr,0,NULL,&size)!=noErr || !size) return @[];
    NSMutableData *ids = [NSMutableData dataWithLength:size];
    if (AudioObjectGetPropertyData(kAudioObjectSystemObject,&addr,0,NULL,&size,ids.mutableBytes)!=noErr) return @[];
    AudioDeviceID *devices = ids.mutableBytes;
    NSMutableArray *out = [NSMutableArray array];
    for (NSUInteger i=0;i<size/sizeof(AudioDeviceID);i++) {
        AudioDeviceID d=devices[i];
        AudioObjectPropertyAddress streams={kAudioDevicePropertyStreamConfiguration,kAudioDevicePropertyScopeInput,kAudioObjectPropertyElementMain};
        UInt32 bytes=0;
        if (AudioObjectGetPropertyDataSize(d,&streams,0,NULL,&bytes)!=noErr || !bytes) continue;
        NSMutableData *raw=[NSMutableData dataWithLength:bytes];
        if (AudioObjectGetPropertyData(d,&streams,0,NULL,&bytes,raw.mutableBytes)!=noErr) continue;
        AudioBufferList *list=raw.mutableBytes;
        UInt32 channels=0;
        for (UInt32 j=0;j<list->mNumberBuffers;j++) channels+=list->mBuffers[j].mNumberChannels;
        if (!channels) continue;
        AudioObjectPropertyAddress uidAddr={kAudioDevicePropertyDeviceUID,kAudioObjectPropertyScopeGlobal,kAudioObjectPropertyElementMain};
        AudioObjectPropertyAddress nameAddr={kAudioObjectPropertyName,kAudioObjectPropertyScopeGlobal,kAudioObjectPropertyElementMain};
        CFStringRef uid=NULL,name=NULL; UInt32 n=sizeof(CFStringRef);
        if (AudioObjectGetPropertyData(d,&uidAddr,0,NULL,&n,&uid)!=noErr || !uid) continue;
        n=sizeof(CFStringRef);
        AudioObjectGetPropertyData(d,&nameAddr,0,NULL,&n,&name);
        NSString *u=CFBridgingRelease(uid);
        NSString *label=name?CFBridgingRelease(name):@"Микрофон";
        [out addObject:@{@"uid":u,@"name":label,@"id":@(d)}];
    }
    return out;
}
- (AudioDeviceID)deviceForUID:(NSString *)uid {
    for (NSDictionary *item in [self inputDevices]) if ([item[@"uid"] isEqualToString:uid]) return [item[@"id"] unsignedIntValue];
    return kAudioObjectUnknown;
}
- (NSTextField *)label:(NSString *)title frame:(NSRect)f view:(NSView *)view {
    NSTextField *label=[NSTextField labelWithString:title]; label.frame=f; [view addSubview:label]; return label;
}
- (NSPopUpButton *)popup:(NSArray *)titles frame:(NSRect)f view:(NSView *)view {
    NSPopUpButton *p=[[NSPopUpButton alloc] initWithFrame:f pullsDown:NO];
    [p addItemsWithTitles:titles]; p.target=self; p.action=@selector(saveSettings:); [view addSubview:p]; return p;
}
- (NSButton *)check:(NSString *)title frame:(NSRect)f view:(NSView *)view {
    NSButton *b=[NSButton checkboxWithTitle:title target:self action:@selector(saveSettings:)];
    b.frame=f; [view addSubview:b]; return b;
}
- (void)refreshPermissionsLabel {
    if (!_permissionsLabel) return;
    BOOL mic=[AVCaptureDevice authorizationStatusForMediaType:AVMediaTypeAudio]==AVAuthorizationStatusAuthorized;
    BOOL trusted=AXIsProcessTrusted();
    NSString *status=[NSString stringWithFormat:@"Микрофон: %@   ·   Автовставка: %@",mic?@"разрешён":@"нет доступа",trusted?@"разрешена":@"нет доступа"];
    if (![_permissionsLabel.stringValue isEqualToString:status]) _permissionsLabel.stringValue=status;
    NSString *guide=trusted
        ? @"Доступ к автовставке разрешён. Проверьте диктовку в текстовом поле."
        : @"Для автовставки нужен универсальный доступ.\n1. Нажмите «Открыть универсальный доступ…».\n2. Включите TinyASR Dictation в системных настройках. Если его нет, добавьте кнопкой «+» из «Программ».\n3. Вернитесь сюда. Статус обновится автоматически.";
    if (_permissionGuide && ![_permissionGuide.stringValue isEqualToString:guide]) _permissionGuide.stringValue=guide;
}
- (void)stopPermissionMonitoring {
    [_permissionTimer invalidate];
    _permissionTimer=nil;
}
- (void)startPermissionMonitoring {
    [self stopPermissionMonitoring];
    __weak typeof(self) weakSelf=self;
    _permissionTimer=[NSTimer timerWithTimeInterval:1.0 repeats:YES block:^(NSTimer *timer) {
        (void)timer;
        [weakSelf refreshPermissionsLabel];
    }];
    [[NSRunLoop mainRunLoop] addTimer:_permissionTimer forMode:NSRunLoopCommonModes];
}
- (void)windowWillClose:(NSNotification *)notification {
    if (notification.object==_settingsWindow) [self stopPermissionMonitoring];
    if (notification.object==_historyWindow && _historyFocus) {
        CFRelease(_historyFocus); _historyFocus = NULL;
    }
}
- (void)openAccessibilitySettings:(id)sender {
    (void)sender;
    NSURL *url=[NSURL URLWithString:@"x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility"];
    if (![[NSWorkspace sharedWorkspace] openURL:url])
        _settingsStatus.stringValue=@"Откройте «Системные настройки → Конфиденциальность и безопасность → Универсальный доступ».";
}
- (void)refreshSettings:(id)sender {
    [self updatePermission]; [self refreshPermissionsLabel];
    SMAppServiceStatus login=SMAppService.mainAppService.status;
    _loginCheck.state=(login==SMAppServiceStatusEnabled || login==SMAppServiceStatusRequiresApproval)?NSControlStateValueOn:NSControlStateValueOff;
    if (login==SMAppServiceStatusRequiresApproval) _settingsStatus.stringValue=@"Подтвердите автозапуск в системных настройках.";
}
- (void)openSettings:(id)sender {
    if (_state) return;
    if (!_settingsWindow) {
        _settingsWindow=[[NSWindow alloc] initWithContentRect:NSMakeRect(0,0,560,693)
            styleMask:NSWindowStyleMaskTitled|NSWindowStyleMaskClosable backing:NSBackingStoreBuffered defer:NO];
        _settingsWindow.title=@"TinyASR Dictation — Настройки";
        _settingsWindow.delegate=self;
        _settingsWindow.releasedWhenClosed=NO; [_settingsWindow center];
        NSView *v=_settingsWindow.contentView;
        NSTextField *heading=[self label:@"Основные настройки" frame:NSMakeRect(24,650,245,28) view:v];
        NSButton *termsButton = [NSButton buttonWithTitle:@"Термины…" target:self action:@selector(editTerms:)];
        termsButton.frame = NSMakeRect(280,647,125,32);
        [v addSubview:termsButton];
        NSButton *replacementsButton = [NSButton buttonWithTitle:@"Замены…" target:self action:@selector(editReplacements:)];
        replacementsButton.frame = NSMakeRect(410,647,128,32);
        [v addSubview:replacementsButton];
        heading.font=[NSFont systemFontOfSize:19 weight:NSFontWeightSemibold];
        _pasteCheck=[self check:@"Автоматически вставлять распознанный текст" frame:NSMakeRect(24,615,512,24) view:v];
        _hudCheck=[self check:@"Показывать окно диктовки и расшифровку" frame:NSMakeRect(24,586,512,24) view:v];
        _loginCheck=[self check:@"Запускать при входе в систему" frame:NSMakeRect(24,557,512,24) view:v];
        _autoStopCheck=[self check:@"Автостоп после завершения фразы" frame:NSMakeRect(24,530,510,24) view:v];
        [self label:@"Горячая клавиша" frame:NSMakeRect(24,511,210,22) view:v];
        _hotkeyPopup=[self popup:[self hotkeyNames] frame:NSMakeRect(244,507,288,30) view:v];
        [self label:@"Режим клавиши" frame:NSMakeRect(24,468,210,22) view:v];
        _hotkeyModePopup=[self popup:@[@"Нажать для начала и остановки", @"Удерживать для записи"]
            frame:NSMakeRect(244,464,288,30) view:v];
        [self label:@"Микрофон" frame:NSMakeRect(24,425,210,22) view:v];
        _audioPopup=[self popup:@[] frame:NSMakeRect(244,421,288,30) view:v];
        [self label:@"Язык распознавания" frame:NSMakeRect(24,382,210,22) view:v];
        _languagePopup=[self popup:@[@"Русский",@"English",@"Українська"] frame:NSMakeRect(244,378,288,30) view:v];
        [self label:@"Потоки распознавания" frame:NSMakeRect(24,339,210,22) view:v];
        _threadsPopup=[self popup:@[@"1",@"2",@"4",@"6",@"8"] frame:NSMakeRect(244,335,288,30) view:v];
        [self label:@"Максимальная высота окна" frame:NSMakeRect(24,296,215,22) view:v];
        _heightPopup=[self popup:@[@"200",@"320",@"480"] frame:NSMakeRect(244,292,288,30) view:v];
        _permissionsLabel=[self label:@"" frame:NSMakeRect(24,245,515,22) view:v];
        _permissionsLabel.font=[NSFont systemFontOfSize:12];
        NSButton *access=[NSButton buttonWithTitle:@"Открыть универсальный доступ…" target:self action:@selector(openAccessibilitySettings:)];
        access.frame=NSMakeRect(24,210,260,29); [v addSubview:access];
        NSButton *refresh=[NSButton buttonWithTitle:@"Обновить статус" target:self action:@selector(refreshSettings:)];
        refresh.frame=NSMakeRect(292,210,200,29); [v addSubview:refresh];
        _settingsStatus=[NSTextField wrappingLabelWithString:@"Настройки сохраняются автоматически."];
        _settingsStatus.frame=NSMakeRect(24,139,512,24); _settingsStatus.textColor=NSColor.secondaryLabelColor; [v addSubview:_settingsStatus];
        _permissionGuide=[NSTextField wrappingLabelWithString:@""];
        _permissionGuide.frame=NSMakeRect(24,14,512,116);
        _permissionGuide.font=[NSFont systemFontOfSize:12];
        _permissionGuide.textColor=NSColor.secondaryLabelColor;
        [v addSubview:_permissionGuide];
    }
    _autoStopCheck.state=[_prefs boolForKey:@"AutoStop"] ? NSControlStateValueOn : NSControlStateValueOff;
    _pasteCheck.state=[_prefs boolForKey:@"AutoPaste"]?NSControlStateValueOn:NSControlStateValueOff;
    _hudCheck.state=[_prefs boolForKey:@"ShowHUD"]?NSControlStateValueOn:NSControlStateValueOff;
    [_hotkeyPopup selectItemAtIndex:_hotkeyChoice];
    [_hotkeyModePopup selectItemAtIndex:[[_prefs stringForKey:@"HotkeyMode"] isEqualToString:@"hold"] ? 1 : 0];
    for (NSUInteger i=0; i<_languageItem.submenu.itemArray.count; i++) {
        if ([_languageItem.submenu.itemArray[i].representedObject isEqual:_language])
            [_languagePopup selectItemAtIndex:(NSInteger)i];
    }
    [_threadsPopup selectItemWithTitle:[NSString stringWithFormat:@"%ld",(long)[_prefs integerForKey:@"Threads"]]];
    [_heightPopup selectItemWithTitle:[NSString stringWithFormat:@"%ld",(long)[_prefs integerForKey:@"HUDHeight"]]];
    [_audioPopup removeAllItems]; [_audioPopup addItemWithTitle:@"Системный по умолчанию"];
    [_audioPopup itemAtIndex:_audioPopup.numberOfItems-1].representedObject=@"";
    NSString *selected=[_prefs stringForKey:@"InputUID"]?:@"";
    for (NSDictionary *device in [self inputDevices]) {
        [_audioPopup addItemWithTitle:device[@"name"]];
        [_audioPopup itemAtIndex:_audioPopup.numberOfItems-1].representedObject=device[@"uid"];
        if ([selected isEqualToString:device[@"uid"]]) [_audioPopup selectItem:[_audioPopup itemAtIndex:_audioPopup.numberOfItems-1]];
    }
    if (selected.length && ![_audioPopup.selectedItem.representedObject isEqualToString:selected]) {
        [_audioPopup addItemWithTitle:@"Ранее выбранный микрофон (недоступен)"];
        [_audioPopup itemAtIndex:_audioPopup.numberOfItems-1].representedObject=selected; [_audioPopup selectItem:[_audioPopup itemAtIndex:_audioPopup.numberOfItems-1]];
    }
    [self refreshSettings:nil];
    [NSApp activateIgnoringOtherApps:YES]; [_settingsWindow makeKeyAndOrderFront:nil];
    [self startPermissionMonitoring];
}
- (void)saveSettings:(id)sender {
    if (_state) { _settingsStatus.stringValue=@"Завершите запись перед изменением настроек."; return; }
    _settingsStatus.stringValue=@"Настройки сохранены.";
    [_prefs setBool:_autoStopCheck.state==NSControlStateValueOn forKey:@"AutoStop"];
    [_prefs setBool:_pasteCheck.state==NSControlStateValueOn forKey:@"AutoPaste"];
    [_prefs setBool:_hudCheck.state==NSControlStateValueOn forKey:@"ShowHUD"];
    [_prefs setObject:_hotkeyModePopup.indexOfSelectedItem==1 ? @"hold" : @"toggle" forKey:@"HotkeyMode"];
    if (sender==_hotkeyModePopup) { _heldHotkey=NO; [self state:0]; }
    [_prefs setInteger:_threadsPopup.selectedItem.title.integerValue forKey:@"Threads"];
    [_prefs setInteger:_heightPopup.selectedItem.title.integerValue forKey:@"HUDHeight"];
    [_prefs setObject:_audioPopup.selectedItem.representedObject?:@"" forKey:@"InputUID"];
    if (sender==_languagePopup) {
        NSInteger index=_languagePopup.indexOfSelectedItem;
        if (index>=0 && index<(NSInteger)_languageItem.submenu.itemArray.count)
            [self changeLanguage:_languageItem.submenu.itemArray[index]];
    }
    NSInteger choice=_hotkeyPopup.indexOfSelectedItem;
    if (choice!=_hotkeyChoice) {
        if ([self registerHotkey:choice]) { [_prefs setInteger:choice forKey:@"Hotkey"]; [self state:0]; }
        else { [_hotkeyPopup selectItemAtIndex:_hotkeyChoice]; _settingsStatus.stringValue=@"Сочетание занято. Сохранена прежняя горячая клавиша."; }
    }
    if (sender==_loginCheck) {
        NSError *err=nil; BOOL ok;
        if (_loginCheck.state==NSControlStateValueOn) ok=[SMAppService.mainAppService registerAndReturnError:&err];
        else ok=[SMAppService.mainAppService unregisterAndReturnError:&err];
        if (!ok) _settingsStatus.stringValue=err.localizedDescription?:@"Не удалось изменить автозапуск.";
        [self refreshSettings:nil];
    }
}

- (void)activeAppChanged:(NSNotification *)notice {
    NSRunningApplication *app = notice.userInfo[NSWorkspaceApplicationKey];
    if (app && app.processIdentifier != NSProcessInfo.processInfo.processIdentifier)
        _lastExternalApp = app;
}
- (void)updatePermission {
    _permissionItem.title = AXIsProcessTrusted() ?
        @"Автовставка: разрешена ✓" : @"Автовставка: разрешить доступ…";
}
- (NSString *)displayText:(NSString *)text {
    NSString *value = text ?: @"";
    return _state == 2 ? ApplyReplacements(value, _activeRules) : value;
}
- (void)setPreview:(NSString *)text {
    NSString *value = text ?: @"";
    NSFont *font = [NSFont systemFontOfSize:15];
    NSDictionary *attrs = @{NSFontAttributeName:font, NSForegroundColorAttributeName:NSColor.whiteColor};
    [_preview.textStorage setAttributedString:[[NSAttributedString alloc] initWithString:value attributes:attrs]];
    [_preview.layoutManager ensureLayoutForTextContainer:_preview.textContainer];
    CGFloat full = ceil([_preview.layoutManager usedRectForTextContainer:_preview.textContainer].size.height) + 10;
    NSScreen *screen = NSScreen.mainScreen ?: NSScreen.screens.firstObject;
    NSRect f = screen ? screen.visibleFrame : NSMakeRect(0,0,1000,800);
    CGFloat viewH = MIN(MAX(full,36), MAX(80,MIN([_prefs integerForKey:@"HUDHeight"],f.size.height*0.65)));
    CGFloat h = viewH + 70;
    [_hud setFrame:NSMakeRect(NSMidX(f)-245,NSMaxY(f)-h-20,490,h) display:YES];
    _body.frame = NSMakeRect(0,0,490,h);
    _heading.frame = NSMakeRect(20,h-38,350,24);
    _stopButton.frame = NSMakeRect(386,h-42,82,30);
    _scroll.frame = NSMakeRect(20,16,450,viewH);
    [_preview setFrameSize:NSMakeSize(436,MAX(full,viewH))];
    [_preview scrollRangeToVisible:NSMakeRange(value.length,0)];
}
- (void)show:(NSString *)heading text:(NSString *)text {
    _heading.stringValue = heading ?: @"";
    [self setPreview:text];
    if ([_prefs boolForKey:@"ShowHUD"]) [_hud orderFrontRegardless];
}
- (void)hideLater {
    NSUInteger g = _generation;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 6*NSEC_PER_SEC), dispatch_get_main_queue(), ^{
        if (self->_state == 0 && self->_generation == g) [self->_hud orderOut:nil];
    });
}
- (void)updateStatusIcon:(NSInteger)s {
    NSString *symbol = s == 2 ? @"mic.fill" : (s == 0 || s == 4 ? @"waveform" : @"ellipsis");
    NSImage *image = [NSImage imageWithSystemSymbolName:symbol accessibilityDescription:@"TinyASR Dictation"];
    if (image) {
        image = [image imageWithSymbolConfiguration:
            [NSImageSymbolConfiguration configurationWithPointSize:15 weight:NSFontWeightMedium]];
        image.template = YES;
        _item.button.image = image;
        _item.button.imagePosition = NSImageLeft;
    }
    _item.button.title = s == 0 ? @"ASR" : (s == 2 ? @"REC" : (s == 4 ? @"TXT" : @"…"));
}
- (void)state:(NSInteger)s {
    _state = s;
    _stopButton.hidden = s != 2;
    BOOL hold = [[_prefs stringForKey:@"HotkeyMode"] isEqualToString:@"hold"];
    NSArray *titles = @[hold ? [NSString stringWithFormat:@"Удерживайте %@ для диктовки",[self hotkeyName]]
                            : [NSString stringWithFormat:@"Начать диктовку (%@)",[self hotkeyName]],
        @"Подготовка…", hold ? @"Завершить диктовку" : [NSString stringWithFormat:@"Завершить диктовку (%@)",[self hotkeyName]],
        @"Распознавание…", @"Расшифровка файла…"];
    _toggleItem.title = titles[s]; _toggleItem.enabled = (s==0 || s==2);
    _languageItem.enabled = (s==0);
    _settingsItem.enabled = (s==0);
    _historyItem.enabled = (s==0);
    _fileItem.enabled = (s==0);
    _saveFileItem.enabled = (s==0 && _lastFileText.length>0);
    if (s!=0) {
        [self stopPermissionMonitoring];
        [_settingsWindow orderOut:nil];
    }
    [self updateStatusIcon:s];
}
- (void)changeLanguage:(NSMenuItem *)sender {
    if (_state) return;
    _language = [sender.representedObject copy];
    [_prefs setObject:_language forKey:@"Language"];
    _languageItem.title = [@"Язык: " stringByAppendingString:sender.title];
    for (NSMenuItem *i in _languageItem.submenu.itemArray)
        i.state = (i==sender ? NSControlStateValueOn : NSControlStateValueOff);
}
- (void)copyLast:(id)sender {
    if (!_last.length) return;
    [[NSPasteboard generalPasteboard] clearContents];
    [[NSPasteboard generalPasteboard] setString:_last forType:NSPasteboardTypeString];
    _resultItem.title = @"Последний текст скопирован";
}
- (void)requestAccessibility:(id)sender {
    NSDictionary *opts = @{(__bridge NSString *)kAXTrustedCheckOptionPrompt:@YES};
    BOOL trusted = AXIsProcessTrustedWithOptions((__bridge CFDictionaryRef)opts);
    _resultItem.title = trusted ? @"Автовставка разрешена" : @"Разрешите TinyASR в системных настройках";
    [self updatePermission];
    [self refreshPermissionsLabel];
}
- (void)fail:(NSString *)message {
    [self state:0];
    _resultItem.title = message;
    [self show:@"TinyASR · ошибка" text:message];
    [self hideLater];
}
- (void)hotkeyEvent:(BOOL)pressed {
    if (![[_prefs stringForKey:@"HotkeyMode"] isEqualToString:@"hold"]) {
        if (pressed) [self toggle:nil];
        return;
    }
    if (pressed) {
        if (_heldHotkey) return; // Игнорировать повторное событие при удержании.
        if (_state == 2 && !_startedByHotkey) { [self stop]; return; }
        if (_state != 0) return;
        _heldHotkey = YES;
        [self toggle:nil];
        return;
    }
    if (!_heldHotkey) return;
    _heldHotkey = NO;
    if (_state == 2) { [self stop]; return; }
    if (_state == 1) {
        // Короткое нажатие во время выдачи разрешения или загрузки модели.
        _generation++;
        [self state:0];
        _resultItem.title = @"Запись отменена: клавиша отпущена до запуска микрофона";
        [_hud orderOut:nil];
        dispatch_async(_worker, ^{
            if (self->_session) tinyasr_session_free(self->_session);
            self->_session = NULL;
        });
    }
}
- (void)toggle:(id)sender {
    if (_state == 2) { [self stop]; return; }
    if (_state != 0) return;
    _startedByHotkey = sender == nil && _heldHotkey;
    _activeRules = ParseReplacements([_prefs stringForKey:@"Replacements"], NULL);
    _lastRawPreview = nil;
    _generation++;
    _target = NSWorkspace.sharedWorkspace.frontmostApplication;
    if (!_target || _target.processIdentifier == NSProcessInfo.processInfo.processIdentifier)
        _target = _lastExternalApp;
    [self updatePermission];
    [self state:1];
    [self show:@"Подготовка TinyASR" text:@"Подключение микрофона…"];
    AVAuthorizationStatus auth = [AVCaptureDevice authorizationStatusForMediaType:AVMediaTypeAudio];
    if (auth == AVAuthorizationStatusAuthorized) { [self prepare]; return; }
    if (auth == AVAuthorizationStatusDenied || auth == AVAuthorizationStatusRestricted) {
        [self fail:@"Разрешите микрофон: Настройки → Конфиденциальность → Микрофон."]; return;
    }
    NSUInteger generation = _generation;
    [AVCaptureDevice requestAccessForMediaType:AVMediaTypeAudio completionHandler:^(BOOL granted) {
        dispatch_async(dispatch_get_main_queue(), ^{
            if (self->_state != 1 || self->_generation != generation) return;
            if (granted) [self prepare];
            else [self fail:@"Нет разрешения на использование микрофона."];
        });
    }];
}
// Модель и все сеансы используются только на рабочей очереди.
- (void)loadModel:(char *)err length:(size_t)length {
    if (_model) return;
    NSString *base = [[NSBundle mainBundle].resourcePath stringByAppendingPathComponent:@"Models"];
    if (![[NSFileManager defaultManager] fileExistsAtPath:base])
        base = [NSHomeDirectory() stringByAppendingPathComponent:@"AI/tinyasr-cli"];
    NSString *asr = [base stringByAppendingPathComponent:@"en-ru-uk.tzf"];
    NSString *vad = [base stringByAppendingPathComponent:@"silero_vad.onnx"];
    _model = tinyasr_load_file(asr.fileSystemRepresentation, vad.fileSystemRepresentation, err, length);
}

- (void)showFileProgress:(NSString *)name {
    _fileWindow = [[NSWindow alloc] initWithContentRect:NSMakeRect(0,0,440,140)
        styleMask:NSWindowStyleMaskTitled backing:NSBackingStoreBuffered defer:NO];
    _fileWindow.title = @"Расшифровка аудиофайла";
    _fileWindow.releasedWhenClosed = NO;
    NSView *view = _fileWindow.contentView;
    _fileStatus = [NSTextField labelWithString:@"Загрузка модели…"];
    _fileStatus.frame = NSMakeRect(20,99,400,22);
    _fileStatus.toolTip = name; [view addSubview:_fileStatus];
    _fileProgress = [[NSProgressIndicator alloc] initWithFrame:NSMakeRect(20,68,400,18)];
    _fileProgress.style = NSProgressIndicatorStyleBar;
    _fileProgress.minValue = 0; _fileProgress.maxValue = 100;
    _fileProgress.doubleValue = 0; [view addSubview:_fileProgress];
    NSButton *cancel = [NSButton buttonWithTitle:@"Отменить" target:self action:@selector(cancelFile:)];
    cancel.frame = NSMakeRect(315,15,105,32);
    cancel.keyEquivalent = @"\033"; [view addSubview:cancel];
    [_fileWindow center];
    [NSApp activateIgnoringOtherApps:YES]; [_fileWindow makeKeyAndOrderFront:nil];
}
- (void)cancelFile:(id)sender {
    (void)sender;
    atomic_store(&_fileCancelled, true);
    _fileStatus.stringValue = @"Отмена после текущего фрагмента…";
}
- (void)editTerms:(id)sender {
    NSAlert *alert = [NSAlert new];
    alert.messageText = @"Имена и термины";
    alert.informativeText = @"Введите по одной подсказке на строку для диктовки и расшифровки файлов.";
    NSScrollView *scroll = [[NSScrollView alloc] initWithFrame:NSMakeRect(0,0,350,160)];
    scroll.hasVerticalScroller = YES;
    NSTextView *editor = [[NSTextView alloc] initWithFrame:scroll.contentView.bounds];
    editor.richText = NO;
    editor.string = [_prefs stringForKey:@"Terms"] ?: @"";
    scroll.documentView = editor;
    alert.accessoryView = scroll;
    alert.window.initialFirstResponder = editor;
    [alert addButtonWithTitle:@"Сохранить"];
    [alert addButtonWithTitle:@"Отменить"];
    if ([alert runModal] == NSAlertFirstButtonReturn) [_prefs setObject:editor.string forKey:@"Terms"];
}
- (void)editReplacements:(id)sender {
    (void)sender;
    NSAlert *alert = [NSAlert new];
    alert.messageText = @"Словарь замен";
    alert.informativeText = @"Одна пара на строку: постгря = PostgreSQL. Можно также использовать → или ->. Замены применяются к готовому тексту.";
    NSScrollView *scroll = [[NSScrollView alloc] initWithFrame:NSMakeRect(0,0,390,180)];
    scroll.hasVerticalScroller = YES;
    NSTextView *editor = [[NSTextView alloc] initWithFrame:scroll.contentView.bounds];
    editor.richText = NO;
    editor.string = [_prefs stringForKey:@"Replacements"] ?: @"";
    scroll.documentView = editor;
    alert.accessoryView = scroll;
    alert.window.initialFirstResponder = editor;
    [alert addButtonWithTitle:@"Сохранить"];
    [alert addButtonWithTitle:@"Отменить"];
    while ([alert runModal] == NSAlertFirstButtonReturn) {
        NSString *error = nil;
        if (ParseReplacements(editor.string, &error)) {
            [_prefs setObject:editor.string forKey:@"Replacements"];
            return;
        }
        NSAlert *invalid = [NSAlert new];
        invalid.messageText = @"Проверьте словарь замен";
        invalid.informativeText = error;
        [invalid runModal];
    }
}

static AXUIElementRef focusedElement(pid_t pid) {
    if (pid <= 0) return NULL;
    AXUIElementRef application = AXUIElementCreateApplication(pid);
    CFTypeRef value = NULL;
    AXError status = AXUIElementCopyAttributeValue(application, kAXFocusedUIElementAttribute, &value);
    CFRelease(application);
    if (status != kAXErrorSuccess || !value) return NULL;
    if (CFGetTypeID(value) != AXUIElementGetTypeID()) { CFRelease(value); return NULL; }
    return (AXUIElementRef)value;
}

- (void)reloadHistory {
    [_history pruneAtDate:NSDate.date error:NULL];
    _historyVisible = [_history search:_historySearch.stringValue ?: @""];
    [_historyTable reloadData];
    [_historyTable deselectAll:nil];
    _historyStatus.stringValue = [NSString stringWithFormat:@"Записей: %lu · хранение 30 дней", (unsigned long)_historyVisible.count];
}
- (void)openHistory:(id)sender {
    (void)sender;
    if (_state) return;
    _historyTarget = NSWorkspace.sharedWorkspace.frontmostApplication;
    if (!_historyTarget || _historyTarget.processIdentifier == NSProcessInfo.processInfo.processIdentifier)
        _historyTarget = _lastExternalApp;
    if (_historyFocus) { CFRelease(_historyFocus); _historyFocus = NULL; }
    if (AXIsProcessTrusted()) _historyFocus = focusedElement(_historyTarget.processIdentifier);
    if (!_historyWindow) {
        _historyWindow = [[NSWindow alloc] initWithContentRect:NSMakeRect(0,0,580,390)
            styleMask:NSWindowStyleMaskTitled|NSWindowStyleMaskClosable
            backing:NSBackingStoreBuffered defer:NO];
        _historyWindow.title = @"История диктовок";
        _historyWindow.releasedWhenClosed = NO;
        [_historyWindow center];
        NSView *view = _historyWindow.contentView;
        _historySaveCheck = [NSButton checkboxWithTitle:@"Сохранять диктовки (30 дней)" target:self action:@selector(toggleHistorySaving:)];
        _historySaveCheck.frame = NSMakeRect(20,348,350,24); [view addSubview:_historySaveCheck];
        _historySearch = [[NSSearchField alloc] initWithFrame:NSMakeRect(20,307,540,28)];
        _historySearch.placeholderString = @"Поиск по тексту";
        _historySearch.delegate = self; [view addSubview:_historySearch];
        NSScrollView *scroll = [[NSScrollView alloc] initWithFrame:NSMakeRect(20,76,540,220)];
        scroll.hasVerticalScroller = YES;
        _historyTable = [[NSTableView alloc] initWithFrame:scroll.contentView.bounds];
        NSTableColumn *date = [[NSTableColumn alloc] initWithIdentifier:@"date"];
        date.title = @"Дата"; date.width = 130; [_historyTable addTableColumn:date];
        NSTableColumn *content = [[NSTableColumn alloc] initWithIdentifier:@"text"];
        content.title = @"Текст"; content.width = 390; [_historyTable addTableColumn:content];
        _historyTable.dataSource = self; _historyTable.delegate = self;
        _historyTable.usesAlternatingRowBackgroundColors = YES;
        _historyTable.target = self; _historyTable.doubleAction = @selector(copyHistory:);
        scroll.documentView = _historyTable; [view addSubview:scroll];
        NSButton *copy = [NSButton buttonWithTitle:@"Копировать" target:self action:@selector(copyHistory:)];
        copy.frame = NSMakeRect(20,35,125,30); [view addSubview:copy];
        NSButton *replay = [NSButton buttonWithTitle:@"Вставить снова" target:self action:@selector(replayHistory:)];
        replay.frame = NSMakeRect(150,35,155,30); [view addSubview:replay];
        NSButton *clear = [NSButton buttonWithTitle:@"Очистить всё…" target:self action:@selector(clearHistory:)];
        clear.frame = NSMakeRect(415,35,145,30); [view addSubview:clear];
        _historyStatus = [NSTextField labelWithString:@""];
        _historyStatus.frame = NSMakeRect(20,10,540,18); [view addSubview:_historyStatus];
    }
    _historySaveCheck.state = [_prefs boolForKey:@"HistoryEnabled"] ? NSControlStateValueOn : NSControlStateValueOff;
    [self reloadHistory];
    [NSApp activateIgnoringOtherApps:YES];
    [_historyWindow makeKeyAndOrderFront:nil];
}
- (void)toggleHistorySaving:(id)sender {
    (void)sender;
    [_prefs setBool:_historySaveCheck.state == NSControlStateValueOn forKey:@"HistoryEnabled"];
    _historyStatus.stringValue = [_prefs boolForKey:@"HistoryEnabled"] ? @"Сохранение включено" : @"Сохранение выключено; прежние записи остаются до очистки или истечения 30 дней";
}
- (void)controlTextDidChange:(NSNotification *)notice {
    if (notice.object == _historySearch) [self reloadHistory];
}
- (NSInteger)numberOfRowsInTableView:(NSTableView *)tableView {
    return tableView == _historyTable ? (NSInteger)_historyVisible.count : 0;
}
- (id)tableView:(NSTableView *)tableView objectValueForTableColumn:(NSTableColumn *)column row:(NSInteger)row {
    if (tableView != _historyTable || row < 0 || row >= (NSInteger)_historyVisible.count) return @"";
    NSDictionary *item = _historyVisible[row];
    if ([column.identifier isEqualToString:@"text"]) return item[@"text"];
    NSDateFormatter *formatter = [NSDateFormatter new];
    formatter.dateStyle = NSDateFormatterShortStyle;
    formatter.timeStyle = NSDateFormatterShortStyle;
    return [formatter stringFromDate:[NSDate dateWithTimeIntervalSince1970:[item[@"time"] doubleValue]]];
}
- (NSString *)selectedHistoryText {
    NSInteger row = _historyTable.selectedRow;
    return row >= 0 && row < (NSInteger)_historyVisible.count ? _historyVisible[row][@"text"] : nil;
}
- (void)copyHistoryText:(NSString *)value status:(NSString *)status {
    NSPasteboard *board = NSPasteboard.generalPasteboard;
    [board clearContents]; [board setString:value forType:NSPasteboardTypeString];
    _historyStatus.stringValue = status;
}
- (void)copyHistory:(id)sender {
    (void)sender;
    NSString *value = [self selectedHistoryText];
    if (value.length) [self copyHistoryText:value status:@"Текст скопирован · вставьте через ⌘V"];
    else _historyStatus.stringValue = @"Выберите запись в списке";
}
- (void)historyPasteFallback:(NSString *)value reason:(NSString *)reason {
    [self copyHistoryText:value status:reason];
    [self show:@"История · вставьте через ⌘V" text:value];
    [self hideLater];
}
- (void)replayHistory:(id)sender {
    (void)sender;
    NSString *value = [self selectedHistoryText];
    if (!value.length) { _historyStatus.stringValue = @"Выберите запись в списке"; return; }
    NSRunningApplication *target = _historyTarget;
    AXUIElementRef expected = _historyFocus ? (AXUIElementRef)CFRetain(_historyFocus) : NULL;
    NSUInteger generation = _generation;
    [_historyWindow orderOut:nil];
    if (!target || !expected || !AXIsProcessTrusted() ||
        target.processIdentifier == NSProcessInfo.processInfo.processIdentifier) {
        if (expected) CFRelease(expected);
        [self historyPasteFallback:value reason:@"Адресата нельзя проверить · текст скопирован"]; return;
    }
    [target activateWithOptions:0];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 250*NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
        AXUIElementRef currentFocus = focusedElement(target.processIdentifier);
        NSRunningApplication *front = NSWorkspace.sharedWorkspace.frontmostApplication;
        BOOL safe = self->_state == 0 && self->_generation == generation &&
            front.processIdentifier == target.processIdentifier && currentFocus && CFEqual(expected, currentFocus);
        if (currentFocus) CFRelease(currentFocus);
        CFRelease(expected);
        if (!safe) { [self historyPasteFallback:value reason:@"Окно изменилось · текст скопирован"]; return; }
        CGEventSourceRef source = CGEventSourceCreate(kCGEventSourceStateHIDSystemState);
        CGEventRef down = CGEventCreateKeyboardEvent(source, kVK_ANSI_V, true);
        CGEventRef up = CGEventCreateKeyboardEvent(source, kVK_ANSI_V, false);
        if (!down || !up) {
            if (down) CFRelease(down); if (up) CFRelease(up); if (source) CFRelease(source);
            [self historyPasteFallback:value reason:@"Вставка недоступна · текст скопирован"]; return;
        }
        NSPasteboard *board = NSPasteboard.generalPasteboard;
        NSInteger before = board.changeCount;
        NSMutableArray *saved = [NSMutableArray array];
        BOOL complete = YES;
        for (NSPasteboardItem *item in board.pasteboardItems) {
            NSPasteboardItem *copy = [NSPasteboardItem new];
            for (NSString *type in item.types) {
                NSData *data = [item dataForType:type];
                if (!data || ![copy setData:data forType:type]) complete = NO;
            }
            [saved addObject:copy];
        }
        if (!complete || before != board.changeCount) {
            CFRelease(down); CFRelease(up); if (source) CFRelease(source);
            [self historyPasteFallback:value reason:@"Буфер обмена изменился · текст скопирован"]; return;
        }
        [board clearContents]; [board setString:value forType:NSPasteboardTypeString];
        NSInteger pasted = board.changeCount;
        CGEventSetFlags(down, kCGEventFlagMaskCommand);
        CGEventSetFlags(up, kCGEventFlagMaskCommand);
        CGEventPost(kCGSessionEventTap, down);
        CGEventPost(kCGSessionEventTap, up);
        CFRelease(down); CFRelease(up); if (source) CFRelease(source);
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 600*NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
            if (board.changeCount != pasted) return;
            [board clearContents];
            if (saved.count) [board writeObjects:saved];
        });
        self->_historyStatus.stringValue = @"Команда повторной вставки отправлена";
        [self show:@"История · команда вставки отправлена" text:value];
        [self hideLater];
    });
}
- (void)clearHistory:(id)sender {
    (void)sender;
    NSAlert *alert = [NSAlert new];
    alert.messageText = @"Очистить всю историю диктовок?";
    alert.informativeText = @"Все сохранённые записи будут удалены с этого Mac.";
    [alert addButtonWithTitle:@"Очистить"];
    [alert addButtonWithTitle:@"Отменить"];
    if ([alert runModal] != NSAlertFirstButtonReturn) return;
    NSError *error = nil;
    if (![_history clear:&error]) { [NSApp presentError:error]; return; }
    [self reloadHistory];
    _historyStatus.stringValue = @"История очищена";
}
- (void)openAudioFile:(id)sender {
    (void)sender;
    if (_state) return;
    [self state:4];
    NSOpenPanel *panel = [NSOpenPanel openPanel];
    panel.title = @"Выберите аудиофайл";
    panel.allowedContentTypes = @[UTTypeAudio];
    NSPopUpButton *languages = [[NSPopUpButton alloc] initWithFrame:NSMakeRect(0,0,290,30) pullsDown:NO];
    [languages addItemsWithTitles:@[@"Язык файла · Авто", @"Русский", @"English", @"Українська"]];
    NSArray *codes = @[@"auto", @"ru", @"en", @"uk"];
    [languages selectItemAtIndex:[codes indexOfObject:_language]];
    panel.accessoryView = languages;
    panel.accessoryViewDisclosed = YES;
    panel.canChooseDirectories = NO; panel.allowsMultipleSelection = NO;
    [NSApp activateIgnoringOtherApps:YES];
    if ([panel runModal] != NSModalResponseOK || !panel.URL) { [self state:0]; return; }
    NSURL *url = panel.URL;
    NSString *name = url.URLByDeletingPathExtension.lastPathComponent ?: @"Расшифровка";
    NSString *terms = [_prefs stringForKey:@"Terms"];
    NSString *language = codes[languages.indexOfSelectedItem];
    uint32_t threads = (uint32_t)MAX(1, MIN(8, [_prefs integerForKey:@"Threads"]));
    NSUInteger generation = ++_generation;
    atomic_store(&_fileCancelled, false);
    [self showFileProgress:name];
    dispatch_async(_worker, ^{
        char reason[512] = {0};
        [self loadModel:reason length:sizeof(reason)];
        NSError *error = nil;
        NSString *subtitles = nil;
        NSString *result = nil;
        BOOL ok = NO;
        if (self->_model && !atomic_load(&self->_fileCancelled)) {
            tinyasr_set_threads(self->_model, threads);
            NSString *para = [NSBundle.mainBundle.resourcePath stringByAppendingPathComponent:@"Models/tinypar.tpar"];
            BOOL formatted = tinyasr_set_para_file(self->_model, para.fileSystemRepresentation, reason, sizeof(reason));
            ok = TranscribeAudioFile(url, self->_model, language, terms, &self->_fileCancelled, ^(double fraction) {
                dispatch_async(dispatch_get_main_queue(), ^{
                    if (self->_state == 4 && self->_generation == generation && !atomic_load(&self->_fileCancelled)) {
                        self->_fileProgress.doubleValue = fraction * 100;
                        self->_fileStatus.stringValue = [NSString stringWithFormat:@"Распознавание · %.0f%%", fraction * 100];
                    }
                });
            }, &result, &subtitles, &error);
            if (formatted) tinyasr_set_para(self->_model, NULL, 0, NULL, 0);
        } else if (!self->_model) {
            error = [NSError errorWithDomain:@"TinyASR.File" code:2
                userInfo:@{NSLocalizedDescriptionKey:reason[0] ? @(reason) : @"Не удалось загрузить модель."}];
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            [self->_fileWindow orderOut:nil]; self->_fileWindow = nil;
            self->_fileStatus = nil; self->_fileProgress = nil;
            if (atomic_load(&self->_fileCancelled)) {
                self->_resultItem.title = @"Расшифровка отменена";
                [self state:0]; return;
            }
            if (!ok || !result.length) {
                NSAlert *alert = [[NSAlert alloc] init];
                alert.messageText = ok ? @"Речь не распознана" : @"Не удалось расшифровать файл";
                alert.informativeText = error.localizedDescription ?: @"Проверьте файл и выбранный язык распознавания.";
                [alert runModal]; [self state:0]; return;
            }
            NSArray *rules = ParseReplacements([self->_prefs stringForKey:@"Replacements"], NULL);
            self->_lastSRT = ApplyReplacementsToSRT(subtitles, rules);
            self->_lastFileText = ApplyReplacements(result, rules); self->_lastFileName = [name copy];
            self->_resultItem.title = @"Расшифровка файла готова";
            [self saveFile:nil];
            [self state:0];
        });
    });
}
- (void)saveFile:(id)sender {
    (void)sender;
    if (!_lastFileText.length) return;
    NSSavePanel *panel = [NSSavePanel savePanel];
    panel.title = @"Сохранить расшифровку";
    NSAlert *format = [NSAlert new];
    format.messageText = @"Формат расшифровки";
    [format addButtonWithTitle:@"Текст TXT"];
    [format addButtonWithTitle:@"Субтитры SRT"];
    [format addButtonWithTitle:@"Отменить"];
    NSInteger choice = [format runModal];
    if (choice == NSAlertThirdButtonReturn) return;
    BOOL srt = choice == NSAlertSecondButtonReturn;
    panel.allowedContentTypes = @[srt ? [UTType typeWithFilenameExtension:@"srt"] : UTTypePlainText];
    panel.nameFieldStringValue = [(_lastFileName ?: @"Расшифровка") stringByAppendingPathExtension:(srt ? @"srt" : @"txt")];
    [NSApp activateIgnoringOtherApps:YES];
    if ([panel runModal] != NSModalResponseOK || !panel.URL) {
        _resultItem.title = @"Расшифровка готова · можно сохранить из меню"; return;
    }
    NSError *error = nil;
    if (![(srt ? _lastSRT : _lastFileText) writeToURL:panel.URL atomically:YES encoding:NSUTF8StringEncoding error:&error]) {
        [NSApp presentError:error]; _resultItem.title = @"Не удалось сохранить расшифровку"; return;
    }
    _resultItem.title = @"Расшифровка сохранена";
}

- (void)prepare {
    NSString *terms = [_prefs stringForKey:@"Terms"];
    NSString *language = [_language copy];
    uint32_t threads = (uint32_t)MAX(1, MIN(8, [_prefs integerForKey:@"Threads"]));
    NSUInteger generation = _generation;
    BOOL autoStop = [_prefs boolForKey:@"AutoStop"];
    dispatch_async(_worker, ^{
        self->_workerAutoStop = autoStop;
        self->_speechRevision++;
        self->_workerGeneration = generation;
        char err[512] = {0};
        [self loadModel:err length:sizeof(err)];
        if (self->_model) {
            tinyasr_set_threads(self->_model, threads);
            self->_session = tinyasr_session_new(self->_model, language.UTF8String, NULL, 4, 0, err, sizeof(err));
        }
        if (self->_session && terms.length) tinyasr_session_set_context(self->_session, terms.UTF8String, NULL, NULL, 0);
        if (!self->_session) {
            NSString *message = [NSString stringWithUTF8String:err] ?: @"Ошибка загрузки модели";
            dispatch_async(dispatch_get_main_queue(), ^{
                if (self->_state == 1 && self->_generation == generation) [self fail:message];
            }); return;
        }
        self->_committed = [NSMutableString string]; self->_draft = @"";
        dispatch_async(dispatch_get_main_queue(), ^{
            if (self->_state == 1 && self->_generation == generation) [self startCapture];
        });
    });
}
- (void)startCapture {
    _engine = [[AVAudioEngine alloc] init];
    AVAudioInputNode *input = _engine.inputNode;
    NSString *uid = [_prefs stringForKey:@"InputUID"];
    if (uid.length) {
        AudioDeviceID device = [self deviceForUID:uid];
        if (device == kAudioObjectUnknown || !input.audioUnit ||
            AudioUnitSetProperty(input.audioUnit, kAudioOutputUnitProperty_CurrentDevice,
                kAudioUnitScope_Global, 0, &device, sizeof(device)) != noErr) {
            [self captureFailed:@"Выбранный микрофон недоступен. Выберите другой в настройках."]; return;
        }
    }
    AVAudioFormat *hw = [input outputFormatForBus:0];
    if (hw.sampleRate <= 0 || hw.channelCount == 0 || hw.commonFormat != AVAudioPCMFormatFloat32 || hw.isInterleaved) {
        [self captureFailed:@"Вход микрофона недоступен или имеет неподдерживаемый формат."]; return;
    }
    _inputFormat = [[AVAudioFormat alloc] initStandardFormatWithSampleRate:hw.sampleRate channels:1];
    _outputFormat = [[AVAudioFormat alloc] initStandardFormatWithSampleRate:16000 channels:1];
    _converter = [[AVAudioConverter alloc] initFromFormat:_inputFormat toFormat:_outputFormat];
    if (!_converter) { [self captureFailed:@"Не удалось создать преобразователь аудио."]; return; }
    NSUInteger generation = _generation;
    [input installTapOnBus:0 bufferSize:1024 format:hw block:^(AVAudioPCMBuffer *buffer, AVAudioTime *time) {
        (void)time;
        if (!buffer.frameLength || !buffer.floatChannelData) return;
        NSData *bytes = [NSData dataWithBytes:buffer.floatChannelData[0] length:buffer.frameLength*sizeof(float)];
        dispatch_async(self->_worker, ^{
            if (!self->_session || self->_workerGeneration != generation) return;
            [self consume:bytes generation:generation];
        });
    }];
    NSError *error = nil;
    if (![_engine startAndReturnError:&error]) {
        [input removeTapOnBus:0];
        [self captureFailed:error.localizedDescription ?: @"Микрофон не запустился."];
        return;
    }
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(audioChanged:)
        name:AVAudioEngineConfigurationChangeNotification object:_engine];
    [self state:2];
    _resultItem.title = @"Запись с микрофона";
    NSString *hint = [[_prefs stringForKey:@"HotkeyMode"] isEqualToString:@"hold"]
        ? (_startedByHotkey ? @"отпустите клавишу для остановки" : @"нажмите Стоп для остановки")
        : [NSString stringWithFormat:@"%@ для остановки",[self hotkeyName]];
    [self show:[NSString stringWithFormat:@"● Запись · %@",hint] text:@"Говорите…"];
}
- (void)captureFailed:(NSString *)message {
    [_engine stop]; _engine = nil;
    dispatch_async(_worker, ^{
        if (self->_session) tinyasr_session_free(self->_session);
        self->_session = NULL;
        dispatch_async(dispatch_get_main_queue(), ^{ [self fail:message]; });
    });
}
- (void)consume:(NSData *)bytes generation:(NSUInteger)g {
    @autoreleasepool {
        AVAudioFrameCount count = (AVAudioFrameCount)(bytes.length/sizeof(float));
        AVAudioPCMBuffer *inbuf = [[AVAudioPCMBuffer alloc] initWithPCMFormat:_inputFormat frameCapacity:count];
        inbuf.frameLength = count;
        memcpy(inbuf.floatChannelData[0], bytes.bytes, bytes.length);
        AVAudioFrameCount capacity = (AVAudioFrameCount)ceil(count*16000.0/_inputFormat.sampleRate)+64;
        AVAudioPCMBuffer *outbuf = [[AVAudioPCMBuffer alloc] initWithPCMFormat:_outputFormat frameCapacity:capacity];
        __block BOOL supplied = NO;
        NSError *error = nil;
        AVAudioConverterOutputStatus status = [_converter convertToBuffer:outbuf error:&error
            withInputFromBlock:^AVAudioBuffer *(AVAudioPacketCount requested, AVAudioConverterInputStatus *outStatus) {
                (void)requested;
                if (supplied) { *outStatus=AVAudioConverterInputStatus_NoDataNow; return nil; }
                supplied=YES; *outStatus=AVAudioConverterInputStatus_HaveData; return inbuf;
            }];
        if (status == AVAudioConverterOutputStatus_Error) return;
        if (outbuf.frameLength) {
            [self events:parseEvents(tinyasr_session_push(_session, outbuf.floatChannelData[0], outbuf.frameLength))];
            NSMutableString *display = [_committed mutableCopy]; appendText(display, _draft);
            NSString *snapshot = [display copy];
            dispatch_async(dispatch_get_main_queue(), ^{
                if (self->_state == 2 && self->_generation == g && snapshot.length &&
                    ![snapshot isEqualToString:self->_lastRawPreview]) {
                    self->_lastRawPreview = snapshot;
                    [self setPreview:[self displayText:snapshot]];
                }
            });
        }
    }
}
- (void)events:(NSArray *)events {
    for (NSDictionary *event in events) {
        NSString *kind = event[@"type"];
        if ([kind isEqualToString:@"commit"]) {
            appendText(_committed, joinWords(event[@"words"])); _draft = @"";
        } else if ([kind isEqualToString:@"replace"]) {
            [_committed setString:joinWords(event[@"words"])]; _draft = @"";
        } else if ([kind isEqualToString:@"partial"]) {
            NSMutableString *p = [joinWords(event[@"open"]) mutableCopy]; appendText(p, joinWords(event[@"tail"]));
            if (![p isEqualToString:_draft]) _speechRevision++;
            _draft = p;
        } else if ([kind isEqualToString:@"eou"] && [event[@"p"] doubleValue] > 0.5 && _workerAutoStop) {
            NSUInteger revision = ++_speechRevision;
            NSUInteger generation = _workerGeneration;
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 2 * NSEC_PER_SEC), _worker, ^{
                if (self->_speechRevision != revision || self->_workerGeneration != generation) return;
                dispatch_async(dispatch_get_main_queue(), ^{
                    if (self->_state == 2 && self->_generation == generation) [self stop];
                });
            });
        }
    }
}
- (void)audioChanged:(NSNotification *)note {
    dispatch_async(dispatch_get_main_queue(), ^{
        if (self->_state != 2 || note.object != self->_engine) return;
        [self state:3];
        self->_inputInterrupted = YES;
        [self finishCapture];
    });
}
- (void)stop {
    [self state:3];
    NSUInteger generation = _generation;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 200 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
        if (self->_state == 3 && self->_generation == generation) [self finishCapture];
    });
}
- (void)finishCapture {
    [NSNotificationCenter.defaultCenter removeObserver:self name:AVAudioEngineConfigurationChangeNotification object:_engine];
    [_engine.inputNode removeTapOnBus:0];
    [_engine stop]; _engine = nil;
    [self show:@"Завершение записи…" text:_preview.string];
    dispatch_async(_worker, ^{
        if (self->_session) {
            AVAudioPCMBuffer *tail = [[AVAudioPCMBuffer alloc] initWithPCMFormat:self->_outputFormat frameCapacity:4096];
            while (tail) {
                tail.frameLength = 0;
                AVAudioConverterOutputStatus status = [self->_converter convertToBuffer:tail error:NULL
                    withInputFromBlock:^AVAudioBuffer *(AVAudioPacketCount count, AVAudioConverterInputStatus *state) {
                        (void)count;
                        *state = AVAudioConverterInputStatus_EndOfStream;
                        return nil;
                    }];
                if (status == AVAudioConverterOutputStatus_Error || !tail.frameLength) break;
                [self events:parseEvents(tinyasr_session_push(self->_session, tail.floatChannelData[0], tail.frameLength))];
                if (status == AVAudioConverterOutputStatus_EndOfStream) break;
            }
            [self events:parseEvents(tinyasr_session_finish(self->_session))];
            tinyasr_session_free(self->_session); self->_session = NULL;
        }
        NSString *result = [self->_committed copy] ?: @"";
        self->_converter = nil;
        dispatch_async(dispatch_get_main_queue(), ^{ [self deliver:result]; });
    });
}
- (void)deliver:(NSString *)result {
    result = ApplyReplacements(result, _activeRules);
    [self state:0];
    if (result.length && [_prefs boolForKey:@"HistoryEnabled"]) {
        NSError *historyError = nil;
        if (![_history addText:result atDate:NSDate.date error:&historyError])
            NSLog(@"Не удалось сохранить историю диктовок: %@", historyError);
    }
    if (_inputInterrupted) {
        _inputInterrupted = NO;
        if (result.length) _last = result;
        _resultItem.title = @"Запись прервана · проверьте микрофон в настройках";
        [self show:_resultItem.title text:result.length ? @"Текст доступен через «Скопировать последний текст»" : @"Речь не распознана"];
        [self hideLater];
        return;
    }
    if (!result.length) {
        _resultItem.title = @"Речь не распознана";
        [self show:@"Диктовка завершена" text:@"Речь не распознана."];
        [self hideLater]; return;
    }
    _last = result;
    [self updatePermission];
    if (![_prefs boolForKey:@"AutoPaste"]) {
        [self copyLast:nil];
        _resultItem.title = @"Автовставка выключена · текст скопирован";
        [self show:@"Скопировано в буфер обмена" text:result];
        [self hideLater]; return;
    }
    if (!AXIsProcessTrusted()) {
        [self copyLast:nil];
        _resultItem.title = @"Нет универсального доступа · текст скопирован";
        [self show:@"Скопировано · разрешите автовставку" text:result];
        [self hideLater]; return;
    }
    NSUInteger generation = _generation;
    NSRunningApplication *target = _target;
    pid_t ownPID = NSProcessInfo.processInfo.processIdentifier;
    [self show:@"Подготовка вставки" text:result];
    // Wait for the global hotkey modifiers to be released, then verify focus.
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 250*NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
        if (self->_state != 0 || self->_generation != generation) return;
        NSRunningApplication *current = NSWorkspace.sharedWorkspace.frontmostApplication;
        if (!target || !current || target.processIdentifier != current.processIdentifier ||
            target.processIdentifier == ownPID) {
            [self copyLast:nil];
            self->_resultItem.title = @"Окно изменилось · вставьте текст через ⌘V";
            [self show:@"Скопировано · окно изменилось" text:result];
            [self hideLater]; return;
        }
        CGEventSourceRef source = CGEventSourceCreate(kCGEventSourceStateHIDSystemState);
        CGEventRef down = CGEventCreateKeyboardEvent(source, kVK_ANSI_V, true);
        CGEventRef up = CGEventCreateKeyboardEvent(source, kVK_ANSI_V, false);
        if (down && up) {
            NSPasteboard *board = NSPasteboard.generalPasteboard;
            NSInteger before = board.changeCount;
            NSMutableArray *saved = [NSMutableArray array];
            BOOL complete = YES;
            for (NSPasteboardItem *item in board.pasteboardItems) {
                NSPasteboardItem *copy = [NSPasteboardItem new];
                for (NSString *type in item.types) {
                    NSData *data = [item dataForType:type];
                    if (!data || ![copy setData:data forType:type]) complete = NO;
                }
                [saved addObject:copy];
            }
            if (!complete || before != board.changeCount) {
                CFRelease(down); CFRelease(up);
                if (source) CFRelease(source);
                self->_resultItem.title = @"Вставка отменена · скопируйте последний текст из меню";
                [self hideLater];
                return;
            }
            [self copyLast:nil];
            NSInteger pasted = board.changeCount;
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 600*NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
                if (board.changeCount != pasted) return;
                [board clearContents];
                if (saved.count) [board writeObjects:saved];
            });
            CGEventSetFlags(down, kCGEventFlagMaskCommand);
            CGEventSetFlags(up, kCGEventFlagMaskCommand);
            CGEventPost(kCGSessionEventTap, down);
            CGEventPost(kCGSessionEventTap, up);
            self->_resultItem.title = @"Команда вставки отправлена";
            [self show:@"Готово · команда вставки отправлена" text:result];
        } else {
            [self copyLast:nil];
            self->_resultItem.title = @"Не удалось отправить вставку · используйте ⌘V";
        }
        if (down) CFRelease(down); if (up) CFRelease(up); if (source) CFRelease(source);
        [self hideLater];
    });
}
- (void)quit:(id)sender {
    if (_state != 0) { _resultItem.title = _state == 4 ? @"Сначала завершите или отмените расшифровку" : @"Сначала завершите запись"; return; }
    [NSApp terminate:nil];
}
- (void)applicationWillTerminate:(NSNotification *)note {
    if (_historyFocus) CFRelease(_historyFocus);
    [self stopPermissionMonitoring];
    if (_hotkey) UnregisterEventHotKey(_hotkey);
    if (_handler) RemoveEventHandler(_handler);
    dispatch_sync(_worker, ^{
        if (self->_session) tinyasr_session_free(self->_session);
        if (self->_model) tinyasr_free(self->_model);
    });
}
@end

int main(int argc, const char *argv[]) {
    @autoreleasepool {
        NSApplication *app = NSApplication.sharedApplication;
        [app setActivationPolicy:NSApplicationActivationPolicyAccessory];
        Dictation *delegate = [[Dictation alloc] init];
        app.delegate = delegate;
        [app run];
    }
    return 0;
}
