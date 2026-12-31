#import <Cocoa/Cocoa.h>
#import <DiskArbitration/DiskArbitration.h>

#include "i18n.hpp"
#include "sd_core.hpp"
#include "title_db.hpp"

#include <dispatch/dispatch.h>
#include <fstream>
#include <string>
#include <unistd.h>
#include <vector>

namespace {

std::string launch_agent_path() {
    const char* home = std::getenv("HOME");
    return std::string(home ? home : "") + "/Library/LaunchAgents/local.kai.switchkit.plist";
}

bool is_autostart_enabled() {
    return ::access(launch_agent_path().c_str(), F_OK) == 0;
}

void set_autostart(bool enable) {
    std::string p = launch_agent_path();
    if (!enable) {
        ::unlink(p.c_str());
        return;
    }
    NSString* dir = [NSString stringWithUTF8String:p.c_str()].stringByDeletingLastPathComponent;
    [[NSFileManager defaultManager] createDirectoryAtPath:dir
                              withIntermediateDirectories:YES
                                               attributes:nil
                                                    error:nil];
    std::string exe = "/Applications/SwitchKit.app/Contents/MacOS/SwitchKit";
    if ([[NSBundle mainBundle].bundlePath hasSuffix:@".app"]) {
        std::string bundle_exe = [NSBundle mainBundle].executablePath.UTF8String;
        if (bundle_exe.rfind("/Applications/", 0) == 0) exe = bundle_exe;
    }
    std::ofstream out(p, std::ios::trunc);
    out << "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n"
        << "<!DOCTYPE plist PUBLIC \"-//Apple//DTD PLIST 1.0//EN\" "
        << "\"http://www.apple.com/DTDs/PropertyList-1.0.dtd\">\n"
        << "<plist version=\"1.0\">\n<dict>\n"
        << "    <key>Label</key><string>local.kai.switchkit</string>\n"
        << "    <key>ProgramArguments</key><array><string>" << exe << "</string></array>\n"
        << "    <key>RunAtLoad</key><true/>\n"
        << "</dict>\n</plist>\n";
}

NSString* format_size(uint64_t bytes, switchkit::Lang lang) {
    double mb = static_cast<double>(bytes) / (1024.0 * 1024.0);
    if (mb >= 1024.0) {
        return [NSString stringWithFormat:@"%.2f %s", mb / 1024.0, switchkit::tr(lang, "ГБ", "GB")];
    }
    if (mb >= 1.0) {
        return [NSString stringWithFormat:@"%.1f %s", mb, switchkit::tr(lang, "МБ", "MB")];
    }
    double kb = static_cast<double>(bytes) / 1024.0;
    return [NSString stringWithFormat:@"%.0f %s", kb, switchkit::tr(lang, "КБ", "KB")];
}

NSString* mod_type_string(const switchkit::ModEntry& m, switchkit::Lang lang) {
    NSMutableArray<NSString*>* parts = [NSMutableArray array];
    if (m.is_sysmodule) [parts addObject:@"Sysmodule"];
    else if (m.is_hos_applet) [parts addObject:[NSString stringWithUTF8String:switchkit::tr(lang, "Тема HOS", "HOS Theme")]];
    else if (m.is_forwarder) [parts addObject:@"Forwarder"];
    if (m.has_romfs) [parts addObject:@"RomFS"];
    if (m.has_exefs) [parts addObject:@"ExeFS"];
    if (m.has_cheats) [parts addObject:@"Cheats"];
    if (parts.count == 0) [parts addObject:[NSString stringWithUTF8String:switchkit::tr(lang, "Контент", "Content")]];
    return [parts componentsJoinedByString:@" + "];
}

} // namespace

@protocol DropZoneDelegate <NSObject>
- (void)dropZoneDidReceivePaths:(NSArray<NSString*>*)paths;
@end

@interface DropZoneView : NSBox
@property (nonatomic, weak) id<DropZoneDelegate> delegate;
@property (nonatomic, strong) NSTextField* label;
@end

@implementation DropZoneView

- (instancetype)initWithFrame:(NSRect)frameRect {
    self = [super initWithFrame:frameRect];
    if (self) {
        self.boxType = NSBoxCustom;
        self.cornerRadius = 8.0;
        self.borderWidth = 1.5;
        self.borderColor = [NSColor separatorColor];
        self.fillColor = [NSColor controlBackgroundColor];
        self.titlePosition = NSNoTitle;

        _label = [NSTextField labelWithString:@"Перетащи сюда папку мода или архив (.zip, .7z, .rar) — уложится на SD без ._* мусора"];
        _label.alignment = NSTextAlignmentCenter;
        _label.textColor = [NSColor secondaryLabelColor];
        _label.font = [NSFont systemFontOfSize:12.0];
        _label.translatesAutoresizingMaskIntoConstraints = NO;
        [self addSubview:_label];

        [NSLayoutConstraint activateConstraints:@[
            [_label.centerXAnchor constraintEqualToAnchor:self.centerXAnchor],
            [_label.centerYAnchor constraintEqualToAnchor:self.centerYAnchor],
            [_label.leadingAnchor constraintGreaterThanOrEqualToAnchor:self.leadingAnchor constant:12.0],
            [_label.trailingAnchor constraintLessThanOrEqualToAnchor:self.trailingAnchor constant:-12.0],
        ]];

        [self registerForDraggedTypes:@[NSPasteboardTypeFileURL]];
    }
    return self;
}

- (NSDragOperation)draggingEntered:(id<NSDraggingInfo>)sender {
    self.borderColor = [NSColor controlAccentColor];
    return NSDragOperationCopy;
}

- (void)draggingExited:(id<NSDraggingInfo>)sender {
    (void)sender;
    self.borderColor = [NSColor separatorColor];
}

- (BOOL)performDragOperation:(id<NSDraggingInfo>)sender {
    self.borderColor = [NSColor separatorColor];
    NSPasteboard* pb = [sender draggingPasteboard];
    NSArray<NSURL*>* urls = [pb readObjectsForClasses:@[[NSURL class]]
                                              options:@{NSPasteboardURLReadingFileURLsOnlyKey: @YES}];
    if (urls.count == 0) return NO;
    NSMutableArray<NSString*>* paths = [NSMutableArray arrayWithCapacity:urls.count];
    for (NSURL* u in urls) {
        if (u.path.length > 0) [paths addObject:u.path];
    }
    if (paths.count > 0 && [self.delegate respondsToSelector:@selector(dropZoneDidReceivePaths:)]) {
        [self.delegate dropZoneDidReceivePaths:paths];
        return YES;
    }
    return NO;
}

@end

@interface SwitchKitController : NSObject <
    NSApplicationDelegate,
    NSMenuDelegate,
    NSWindowDelegate,
    NSTableViewDataSource,
    NSTableViewDelegate,
    DropZoneDelegate>

@property (nonatomic, strong) NSStatusItem* statusItem;
@property (nonatomic, strong) NSMenu* menu;
@property (nonatomic, strong) NSMenuItem* sdStatusMenuItem;
@property (nonatomic, strong) NSMenuItem* openMenuItem;
@property (nonatomic, strong) NSMenuItem* cleanMenuItem;
@property (nonatomic, strong) NSMenuItem* ejectMenuItem;
@property (nonatomic, strong) NSMenuItem* updateDbMenuItem;
@property (nonatomic, strong) NSMenuItem* autostartMenuItem;
@property (nonatomic, strong) NSMenuItem* langMenuItem;
@property (nonatomic, strong) NSMenuItem* langRuItem;
@property (nonatomic, strong) NSMenuItem* langEnItem;
@property (nonatomic, strong) NSMenuItem* quitMenuItem;

@property (nonatomic, strong) NSWindow* window;
@property (nonatomic, strong) NSTabView* tabView;
@property (nonatomic, strong) DropZoneView* dropZone;
@property (nonatomic, strong) NSTextField* headerLabel;
@property (nonatomic, strong) NSTextField* footerLabel;
@property (nonatomic, strong) NSButton* langToggleButton;
@property (nonatomic, strong) NSButton* refreshButton;
@property (nonatomic, strong) NSButton* cleanButton;
@property (nonatomic, strong) NSButton* ejectButton;
@property (nonatomic, strong) NSButton* installButton;
@property (nonatomic, strong) NSButton* revealButton;
@property (nonatomic, strong) NSTableView* modsTable;

@property (nonatomic, strong) NSTextField* jksvInfoLabel;
@property (nonatomic, strong) NSTextField* albumInfoLabel;
@property (nonatomic, strong) NSTextField* ocInfoLabel;
@property (nonatomic, strong) NSTextField* audioInfoLabel;

@property (nonatomic, assign) DASessionRef daSession;
@property (nonatomic, strong) dispatch_queue_t workerQueue;
@property (nonatomic, assign) BOOL busy;
@property (nonatomic, copy) NSString* statusMessage;

@end

static void da_disk_callback(DADiskRef disk, void* context);

@implementation SwitchKitController {
    switchkit::TitleDB _titleDb;
    switchkit::SdVolumeInfo _sd;
    std::vector<switchkit::ModEntry> _mods;
    switchkit::Lang _lang;
}

- (NSString*)tr:(const char*)ru en:(const char*)en {
    return [NSString stringWithUTF8String:switchkit::tr(_lang, ru, en)];
}

- (void)loadLanguagePreference {
    NSString* saved = [[NSUserDefaults standardUserDefaults] stringForKey:@"language"];
    if ([saved isEqualToString:@"ru"]) {
        _lang = switchkit::Lang::Ru;
    } else if ([saved isEqualToString:@"en"]) {
        _lang = switchkit::Lang::En;
    } else {
        NSString* pref = [NSLocale preferredLanguages].firstObject;
        _lang = [pref hasPrefix:@"ru"] ? switchkit::Lang::Ru : switchkit::Lang::En;
    }
}

- (void)applicationDidFinishLaunching:(NSNotification*)notification {
    (void)notification;
    [self loadLanguagePreference];
    _workerQueue = dispatch_queue_create("local.kai.switchkit.worker", DISPATCH_QUEUE_SERIAL);
    _titleDb.load_cache(switchkit::default_titledb_cache_path());

    [self setupMenuBar];
    [self setupDiskArbitration];
    [self refreshSdStateAsyncWithMessage:nil];
}

- (void)applicationWillTerminate:(NSNotification*)notification {
    (void)notification;
    if (_daSession) {
        DASessionUnscheduleFromRunLoop(_daSession, CFRunLoopGetMain(), kCFRunLoopDefaultMode);
        CFRelease(_daSession);
        _daSession = nullptr;
    }
}

- (void)setupMenuBar {
    self.statusItem = [[NSStatusBar systemStatusBar] statusItemWithLength:NSVariableStatusItemLength];
    if (self.statusItem.button) {
        NSImage* img = [NSImage imageWithSystemSymbolName:@"sdcard.fill"
                                 accessibilityDescription:@"SwitchKit"];
        if (img) {
            [img setTemplate:YES];
            self.statusItem.button.image = img;
            self.statusItem.button.imagePosition = NSImageLeft;
        }
    }

    self.menu = [[NSMenu alloc] initWithTitle:@"SwitchKit"];
    self.menu.delegate = self;
    self.menu.autoenablesItems = NO;

    self.sdStatusMenuItem = [[NSMenuItem alloc] initWithTitle:@"" action:nil keyEquivalent:@""];
    self.sdStatusMenuItem.enabled = NO;

    self.openMenuItem = [[NSMenuItem alloc] initWithTitle:@""
                                                   action:@selector(openMainWindow:)
                                            keyEquivalent:@"o"];
    self.openMenuItem.target = self;

    self.cleanMenuItem = [[NSMenuItem alloc] initWithTitle:@""
                                                    action:@selector(cleanJunkAction:)
                                             keyEquivalent:@""];
    self.cleanMenuItem.target = self;

    self.ejectMenuItem = [[NSMenuItem alloc] initWithTitle:@""
                                                    action:@selector(ejectSdAction:)
                                             keyEquivalent:@"e"];
    self.ejectMenuItem.target = self;

    self.updateDbMenuItem = [[NSMenuItem alloc] initWithTitle:@""
                                                       action:@selector(updateTitleDbAction:)
                                                keyEquivalent:@""];
    self.updateDbMenuItem.target = self;

    self.autostartMenuItem = [[NSMenuItem alloc] initWithTitle:@""
                                                        action:@selector(toggleAutostartAction:)
                                                 keyEquivalent:@""];
    self.autostartMenuItem.target = self;

    self.langMenuItem = [[NSMenuItem alloc] initWithTitle:@"Язык / Language" action:nil keyEquivalent:@""];
    NSMenu* langSubmenu = [[NSMenu alloc] initWithTitle:@"Language"];
    self.langRuItem = [[NSMenuItem alloc] initWithTitle:@"Русский" action:@selector(selectRussian:) keyEquivalent:@""];
    self.langRuItem.target = self;
    self.langEnItem = [[NSMenuItem alloc] initWithTitle:@"English" action:@selector(selectEnglish:) keyEquivalent:@""];
    self.langEnItem.target = self;
    [langSubmenu addItem:self.langRuItem];
    [langSubmenu addItem:self.langEnItem];
    self.langMenuItem.submenu = langSubmenu;

    self.quitMenuItem = [[NSMenuItem alloc] initWithTitle:@""
                                                   action:@selector(quitAction:)
                                            keyEquivalent:@"q"];
    self.quitMenuItem.target = self;

    [self.menu addItem:self.sdStatusMenuItem];
    [self.menu addItem:[NSMenuItem separatorItem]];
    [self.menu addItem:self.openMenuItem];
    [self.menu addItem:self.cleanMenuItem];
    [self.menu addItem:self.ejectMenuItem];
    [self.menu addItem:[NSMenuItem separatorItem]];
    [self.menu addItem:self.updateDbMenuItem];
    [self.menu addItem:self.autostartMenuItem];
    [self.menu addItem:self.langMenuItem];
    [self.menu addItem:[NSMenuItem separatorItem]];
    [self.menu addItem:self.quitMenuItem];

    [self applyLanguageToMenu];
    self.statusItem.menu = self.menu;
    [self updateStatusBadge];
}

- (void)applyLanguageToMenu {
    self.openMenuItem.title = [self tr:"Открыть SwitchKit..." en:"Open SwitchKit..."];
    self.cleanMenuItem.title = [self tr:"Очистить ._* мусор на SD" en:"Clean ._* Junk on SD"];
    self.ejectMenuItem.title = [self tr:"Очистить и извлечь SD" en:"Clean & Eject SD"];
    self.updateDbMenuItem.title = [self tr:"Обновить базу TitleDB" en:"Update TitleDB"];
    self.autostartMenuItem.title = [self tr:"Автозапуск при входе" en:"Launch at Login"];
    self.langMenuItem.title = [self tr:"Язык / Language" en:"Language / Язык"];
    self.langRuItem.state = (_lang == switchkit::Lang::Ru) ? NSControlStateValueOn : NSControlStateValueOff;
    self.langEnItem.state = (_lang == switchkit::Lang::En) ? NSControlStateValueOn : NSControlStateValueOff;
    self.quitMenuItem.title = [self tr:"Выход" en:"Quit"];
}

- (void)selectRussian:(id)sender {
    (void)sender;
    _lang = switchkit::Lang::Ru;
    [[NSUserDefaults standardUserDefaults] setObject:@"ru" forKey:@"language"];
    [self applyLanguageToMenu];
    [self applyLanguageToWindow];
    [self reloadWindowUI];
}

- (void)selectEnglish:(id)sender {
    (void)sender;
    _lang = switchkit::Lang::En;
    [[NSUserDefaults standardUserDefaults] setObject:@"en" forKey:@"language"];
    [self applyLanguageToMenu];
    [self applyLanguageToWindow];
    [self reloadWindowUI];
}

- (void)toggleLanguageAction:(id)sender {
    (void)sender;
    if (_lang == switchkit::Lang::Ru) {
        [self selectEnglish:nil];
    } else {
        [self selectRussian:nil];
    }
}

- (void)setupDiskArbitration {
    _daSession = DASessionCreate(kCFAllocatorDefault);
    if (!_daSession) return;
    DARegisterDiskAppearedCallback(_daSession, nullptr, da_disk_callback, (__bridge void*)self);
    DARegisterDiskDisappearedCallback(_daSession, nullptr, da_disk_callback, (__bridge void*)self);
    DASessionScheduleWithRunLoop(_daSession, CFRunLoopGetMain(), kCFRunLoopDefaultMode);
}

- (void)updateStatusBadge {
    if (!self.statusItem.button) return;
    if (self.statusItem.button.image) {
        self.statusItem.button.title = _sd.valid() ? @"●" : @"";
    } else {
        self.statusItem.button.title = _sd.valid() ? @"SK●" : @"SK";
    }
}

- (void)menuWillOpen:(NSMenu*)menu {
    (void)menu;
    [self applyLanguageToMenu];
    if (_sd.valid()) {
        NSString* freeStr = format_size(_sd.free_bytes, _lang);
        self.sdStatusMenuItem.title = [NSString stringWithFormat:[self tr:"SD: %s (%@ свободно, модов: %zu)"
                                                                       en:"SD: %s (%@ free, mods: %zu)"],
                                       _sd.volume_name.c_str(), freeStr, _mods.size()];
        self.cleanMenuItem.enabled = !_busy;
        self.ejectMenuItem.enabled = !_busy;
    } else {
        self.sdStatusMenuItem.title = [self tr:"SD: подключи Switch через Hekate UMS"
                                            en:"SD: connect Switch via Hekate UMS"];
        self.cleanMenuItem.enabled = NO;
        self.ejectMenuItem.enabled = NO;
    }
    self.autostartMenuItem.state = is_autostart_enabled() ? NSControlStateValueOn : NSControlStateValueOff;
    [self updateStatusBadge];
}

- (void)refreshSdStateAsyncWithMessage:(NSString*)msg {
    dispatch_async(_workerQueue, ^{
        switchkit::SdVolumeInfo sd = switchkit::detect_switch_sd("/Volumes");
        std::vector<switchkit::ModEntry> mods;
        if (sd.valid()) {
            mods = switchkit::scan_mods(sd.mount_path, self->_titleDb);
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            self->_sd = std::move(sd);
            self->_mods = std::move(mods);
            if (msg) self.statusMessage = msg;
            [self updateStatusBadge];
            [self reloadWindowUI];
        });
    });
}

- (void)ensureWindowCreated {
    if (self.window) return;

    NSRect frame = NSMakeRect(0, 0, 720, 500);
    NSWindowStyleMask style = NSWindowStyleMaskTitled | NSWindowStyleMaskClosable |
                              NSWindowStyleMaskMiniaturizable | NSWindowStyleMaskResizable;
    self.window = [[NSWindow alloc] initWithContentRect:frame
                                              styleMask:style
                                                backing:NSBackingStoreBuffered
                                                  defer:NO];
    self.window.title = @"SwitchKit";
    self.window.minSize = NSMakeSize(640, 420);
    self.window.delegate = self;
    [self.window center];

    self.tabView = [[NSTabView alloc] initWithFrame:self.window.contentView.bounds];
    self.tabView.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
    [self.window.contentView addSubview:self.tabView];

    // Tab 1: SD и Моды
    NSTabViewItem* sdTab = [[NSTabViewItem alloc] initWithIdentifier:@"sd"];
    [self buildSdTabView:sdTab.view];
    [self.tabView addTabViewItem:sdTab];

    // Tab 2..5 placeholders
    self.jksvInfoLabel = [self addPlaceholderTab:self.tabView
                                      identifier:@"jksv"
                                           label:@"Сейвы (JKSV)"
                                          branch:@"feat/save-vault"
                                     description:@"Автобэкап JKSV/ с историей версий и кросс-конвертацией сохранений (Stardew Valley, Terraria, Skyrim и др.)."];
    self.albumInfoLabel = [self addPlaceholderTab:self.tabView
                                       identifier:@"album"
                                            label:@"Альбом"
                                           branch:@"feat/album-sync"
                                      description:@"Выгрузка скриншотов и клипов из Nintendo/Album с расшифровкой Title ID и раскладкой по папкам игр."];
    self.ocInfoLabel = [self addPlaceholderTab:self.tabView
                                    identifier:@"oc"
                                         label:@"Разгон (OC)"
                                        branch:@"feat/oc-editor"
                                   description:@"Графический редактор профилей sys-clk / Horizon OC под Mariko/OLED/Erista/Lite с учётом модов 60 FPS и 21:9."];
    self.audioInfoLabel = [self addPlaceholderTab:self.tabView
                                       identifier:@"audio"
                                            label:@"Звук"
                                           branch:@"feat/audio-bridge"
                                      description:@"Лёгкий аудио-мост Switch → Mac (SysDVR audio-only / USB Line-In) для вывода звука в общие наушники без BT-лимита."];
    [self applyLanguageToWindow];
}

- (NSTextField*)addPlaceholderTab:(NSTabView*)tabs
                       identifier:(NSString*)ident
                            label:(NSString*)label
                           branch:(NSString*)branch
                      description:(NSString*)desc {
    NSTabViewItem* item = [[NSTabViewItem alloc] initWithIdentifier:ident];
    item.label = label;
    NSView* root = item.view;

    NSTextField* title = [NSTextField labelWithString:[NSString stringWithFormat:@"%@ — модуль в очереди (%@)", label, branch]];
    title.font = [NSFont boldSystemFontOfSize:15.0];
    title.translatesAutoresizingMaskIntoConstraints = NO;

    NSTextField* body = [NSTextField wrappingLabelWithString:desc];
    body.textColor = [NSColor secondaryLabelColor];
    body.translatesAutoresizingMaskIntoConstraints = NO;

    NSTextField* sdInfo = [NSTextField labelWithString:@"Статус на SD: проверка..."];
    sdInfo.font = [NSFont monospacedSystemFontOfSize:12.0 weight:NSFontWeightRegular];
    sdInfo.translatesAutoresizingMaskIntoConstraints = NO;

    [root addSubview:title];
    [root addSubview:body];
    [root addSubview:sdInfo];

    [NSLayoutConstraint activateConstraints:@[
        [title.topAnchor constraintEqualToAnchor:root.topAnchor constant:28.0],
        [title.leadingAnchor constraintEqualToAnchor:root.leadingAnchor constant:24.0],
        [body.topAnchor constraintEqualToAnchor:title.bottomAnchor constant:12.0],
        [body.leadingAnchor constraintEqualToAnchor:root.leadingAnchor constant:24.0],
        [body.trailingAnchor constraintEqualToAnchor:root.trailingAnchor constant:-24.0],
        [sdInfo.topAnchor constraintEqualToAnchor:body.bottomAnchor constant:16.0],
        [sdInfo.leadingAnchor constraintEqualToAnchor:root.leadingAnchor constant:24.0],
    ]];

    [tabs addTabViewItem:item];
    return sdInfo;
}

- (void)buildSdTabView:(NSView*)root {
    self.headerLabel = [NSTextField labelWithString:@"SD не подключена"];
    self.headerLabel.font = [NSFont boldSystemFontOfSize:13.0];
    self.headerLabel.lineBreakMode = NSLineBreakByTruncatingTail;
    [self.headerLabel setContentCompressionResistancePriority:NSLayoutPriorityDefaultLow
                                               forOrientation:NSLayoutConstraintOrientationHorizontal];
    self.headerLabel.translatesAutoresizingMaskIntoConstraints = NO;

    self.refreshButton = [NSButton buttonWithTitle:@"" target:self action:@selector(refreshButtonAction:)];
    self.refreshButton.translatesAutoresizingMaskIntoConstraints = NO;

    self.langToggleButton = [NSButton buttonWithTitle:@"RU / EN" target:self action:@selector(toggleLanguageAction:)];
    self.langToggleButton.translatesAutoresizingMaskIntoConstraints = NO;

    self.installButton = [NSButton buttonWithTitle:@"" target:self action:@selector(pickAndInstallMod:)];
    self.installButton.translatesAutoresizingMaskIntoConstraints = NO;

    self.revealButton = [NSButton buttonWithTitle:@"" target:self action:@selector(revealModInFinder:)];
    self.revealButton.enabled = NO;
    self.revealButton.translatesAutoresizingMaskIntoConstraints = NO;

    self.cleanButton = [NSButton buttonWithTitle:@"" target:self action:@selector(cleanJunkAction:)];
    self.cleanButton.translatesAutoresizingMaskIntoConstraints = NO;

    self.ejectButton = [NSButton buttonWithTitle:@"" target:self action:@selector(ejectSdAction:)];
    self.ejectButton.translatesAutoresizingMaskIntoConstraints = NO;

    self.dropZone = [[DropZoneView alloc] initWithFrame:NSZeroRect];
    self.dropZone.delegate = self;
    self.dropZone.translatesAutoresizingMaskIntoConstraints = NO;

    NSScrollView* scroll = [[NSScrollView alloc] initWithFrame:NSZeroRect];
    scroll.hasVerticalScroller = YES;
    scroll.borderType = NSBezelBorder;
    scroll.translatesAutoresizingMaskIntoConstraints = NO;

    self.modsTable = [[NSTableView alloc] initWithFrame:NSZeroRect];
    self.modsTable.dataSource = self;
    self.modsTable.delegate = self;
    self.modsTable.usesAlternatingRowBackgroundColors = YES;
    self.modsTable.rowHeight = 24.0;

    NSTableColumn* colOn = [[NSTableColumn alloc] initWithIdentifier:@"enabled"];
    colOn.title = @"Вкл";
    colOn.width = 40.0;
    colOn.minWidth = 40.0;
    colOn.maxWidth = 46.0;

    NSTableColumn* colName = [[NSTableColumn alloc] initWithIdentifier:@"name"];
    colName.title = @"Игра / Модуль";
    colName.width = 240.0;
    colName.minWidth = 140.0;

    NSTableColumn* colTid = [[NSTableColumn alloc] initWithIdentifier:@"tid"];
    colTid.title = @"Title ID";
    colTid.width = 145.0;
    colTid.minWidth = 135.0;

    NSTableColumn* colType = [[NSTableColumn alloc] initWithIdentifier:@"type"];
    colType.title = @"Тип";
    colType.width = 135.0;
    colType.minWidth = 90.0;

    NSTableColumn* colSize = [[NSTableColumn alloc] initWithIdentifier:@"size"];
    colSize.title = @"Размер";
    colSize.width = 80.0;
    colSize.minWidth = 65.0;

    [self.modsTable addTableColumn:colOn];
    [self.modsTable addTableColumn:colName];
    [self.modsTable addTableColumn:colTid];
    [self.modsTable addTableColumn:colType];
    [self.modsTable addTableColumn:colSize];
    scroll.documentView = self.modsTable;

    self.footerLabel = [NSTextField labelWithString:@"Готово."];
    self.footerLabel.font = [NSFont systemFontOfSize:11.5];
    self.footerLabel.textColor = [NSColor secondaryLabelColor];
    self.footerLabel.lineBreakMode = NSLineBreakByTruncatingTail;
    [self.footerLabel setContentCompressionResistancePriority:NSLayoutPriorityDefaultLow
                                               forOrientation:NSLayoutConstraintOrientationHorizontal];
    self.footerLabel.translatesAutoresizingMaskIntoConstraints = NO;

    [root addSubview:self.headerLabel];
    [root addSubview:self.refreshButton];
    [root addSubview:self.langToggleButton];
    [root addSubview:self.installButton];
    [root addSubview:self.revealButton];
    [root addSubview:self.cleanButton];
    [root addSubview:self.ejectButton];
    [root addSubview:self.dropZone];
    [root addSubview:scroll];
    [root addSubview:self.footerLabel];

    [NSLayoutConstraint activateConstraints:@[
        [self.headerLabel.topAnchor constraintEqualToAnchor:root.topAnchor constant:12.0],
        [self.headerLabel.leadingAnchor constraintEqualToAnchor:root.leadingAnchor constant:14.0],
        [self.headerLabel.trailingAnchor constraintLessThanOrEqualToAnchor:self.refreshButton.leadingAnchor constant:-10.0],

        [self.langToggleButton.centerYAnchor constraintEqualToAnchor:self.headerLabel.centerYAnchor],
        [self.langToggleButton.trailingAnchor constraintEqualToAnchor:root.trailingAnchor constant:-14.0],

        [self.refreshButton.centerYAnchor constraintEqualToAnchor:self.headerLabel.centerYAnchor],
        [self.refreshButton.trailingAnchor constraintEqualToAnchor:self.langToggleButton.leadingAnchor constant:-8.0],

        [self.installButton.topAnchor constraintEqualToAnchor:self.headerLabel.bottomAnchor constant:10.0],
        [self.installButton.leadingAnchor constraintEqualToAnchor:root.leadingAnchor constant:14.0],

        [self.revealButton.centerYAnchor constraintEqualToAnchor:self.installButton.centerYAnchor],
        [self.revealButton.leadingAnchor constraintEqualToAnchor:self.installButton.trailingAnchor constant:8.0],

        [self.ejectButton.centerYAnchor constraintEqualToAnchor:self.installButton.centerYAnchor],
        [self.ejectButton.trailingAnchor constraintEqualToAnchor:root.trailingAnchor constant:-14.0],

        [self.cleanButton.centerYAnchor constraintEqualToAnchor:self.installButton.centerYAnchor],
        [self.cleanButton.trailingAnchor constraintEqualToAnchor:self.ejectButton.leadingAnchor constant:-8.0],

        [self.dropZone.topAnchor constraintEqualToAnchor:self.installButton.bottomAnchor constant:10.0],
        [self.dropZone.leadingAnchor constraintEqualToAnchor:root.leadingAnchor constant:14.0],
        [self.dropZone.trailingAnchor constraintEqualToAnchor:root.trailingAnchor constant:-14.0],
        [self.dropZone.heightAnchor constraintEqualToConstant:48.0],

        [scroll.topAnchor constraintEqualToAnchor:self.dropZone.bottomAnchor constant:10.0],
        [scroll.leadingAnchor constraintEqualToAnchor:root.leadingAnchor constant:14.0],
        [scroll.trailingAnchor constraintEqualToAnchor:root.trailingAnchor constant:-14.0],
        [scroll.bottomAnchor constraintEqualToAnchor:self.footerLabel.topAnchor constant:-8.0],

        [self.footerLabel.leadingAnchor constraintEqualToAnchor:root.leadingAnchor constant:14.0],
        [self.footerLabel.trailingAnchor constraintEqualToAnchor:root.trailingAnchor constant:-14.0],
        [self.footerLabel.bottomAnchor constraintEqualToAnchor:root.bottomAnchor constant:-10.0],
    ]];
}

- (void)applyLanguageToWindow {
    if (!self.window) return;
    self.langToggleButton.title = (_lang == switchkit::Lang::Ru) ? @"RU / EN" : @"EN / RU";
    self.refreshButton.title = [self tr:"Обновить" en:"Refresh"];
    self.installButton.title = [self tr:"+ Установить мод..." en:"+ Install Mod..."];
    self.revealButton.title = [self tr:"Показать в Finder" en:"Reveal in Finder"];
    self.cleanButton.title = [self tr:"Очистить ._*" en:"Clean ._*"];
    self.ejectButton.title = [self tr:"Извлечь SD" en:"Eject SD"];
    self.dropZone.label.stringValue = [self tr:"Перетащи сюда папку мода или архив (.zip, .7z, .rar) — уложится на SD без ._* мусора"
                                            en:"Drop mod folder or archive (.zip, .7z, .rar) here — installs to SD without ._* junk"];

    NSArray<NSTableColumn*>* cols = self.modsTable.tableColumns;
    if (cols.count >= 5) {
        cols[0].title = [self tr:"Вкл" en:"On"];
        cols[1].title = [self tr:"Игра / Модуль" en:"Game / Module"];
        cols[2].title = @"Title ID";
        cols[3].title = [self tr:"Тип" en:"Type"];
        cols[4].title = [self tr:"Размер" en:"Size"];
    }

    NSArray<NSTabViewItem*>* items = self.tabView.tabViewItems;
    if (items.count >= 5) {
        items[0].label = [self tr:"SD и Моды" en:"SD & Mods"];
        items[1].label = [self tr:"Сейвы (JKSV)" en:"Saves (JKSV)"];
        items[2].label = [self tr:"Альбом" en:"Album"];
        items[3].label = [self tr:"Разгон (OC)" en:"OC Editor"];
        items[4].label = [self tr:"Звук" en:"Audio"];
    }
}

- (void)reloadWindowUI {
    if (!self.window) return;

    if (_sd.valid()) {
        self.headerLabel.stringValue = [NSString stringWithFormat:[self tr:"%s — свободно %@ из %@"
                                                                        en:"%s — %@ free of %@"],
                                        _sd.volume_name.c_str(),
                                        format_size(_sd.free_bytes, _lang),
                                        format_size(_sd.total_bytes, _lang)];
    } else {
        self.headerLabel.stringValue = [self tr:"Switch SD не подключена (запусти Hekate UMS)"
                                             en:"Switch SD not connected (start Hekate UMS)"];
    }

    BOOL canAct = _sd.valid() && !_busy;
    self.cleanButton.enabled = canAct;
    self.ejectButton.enabled = canAct;
    self.installButton.enabled = canAct;
    self.modsTable.enabled = canAct;

    if (self.statusMessage.length > 0) {
        self.footerLabel.stringValue = self.statusMessage;
    } else if (_sd.valid()) {
        self.footerLabel.stringValue = [NSString stringWithFormat:[self tr:"Найдено модов и модулей: %zu  |  База TitleDB: %zu"
                                                                        en:"Mods & modules: %zu  |  TitleDB: %zu"],
                                        _mods.size(), _titleDb.size()];
    } else {
        self.footerLabel.stringValue = [self tr:"Ожидание подключения Switch SD..."
                                             en:"Waiting for Switch SD..."];
    }

    self.jksvInfoLabel.stringValue = _sd.valid()
        ? (_sd.has_jksv ? [self tr:"Статус на SD: найдена папка JKSV/" en:"SD status: JKSV/ folder found"]
                        : [self tr:"Статус на SD: папка JKSV/ не найдена" en:"SD status: JKSV/ folder not found"])
        : [self tr:"Статус на SD: карта не подключена" en:"SD status: card not connected"];
    self.albumInfoLabel.stringValue = _sd.valid()
        ? (_sd.has_album ? [self tr:"Статус на SD: найдена папка Nintendo/Album" en:"SD status: Nintendo/Album found"]
                         : [self tr:"Статус на SD: папка Nintendo/Album не найдена" en:"SD status: Nintendo/Album not found"])
        : [self tr:"Статус на SD: карта не подключена" en:"SD status: card not connected"];
    self.ocInfoLabel.stringValue = _sd.valid()
        ? (_sd.has_sysclk ? [self tr:"Статус на SD: найден config/sys-clk/config.ini" en:"SD status: config/sys-clk/config.ini found"]
                          : [self tr:"Статус на SD: config/sys-clk/config.ini не найден" en:"SD status: config/sys-clk/config.ini not found"])
        : [self tr:"Статус на SD: карта не подключена" en:"SD status: card not connected"];
    self.audioInfoLabel.stringValue = [self tr:"Статус на Mac: ожидание реализации аудио-моста"
                                            en:"Mac status: waiting for audio bridge implementation"];

    [self.modsTable reloadData];
    NSInteger sel = self.modsTable.selectedRow;
    self.revealButton.enabled = (_sd.valid() && !_busy && sel >= 0 && static_cast<size_t>(sel) < _mods.size());
}

- (void)windowWillClose:(NSNotification*)notification {
    (void)notification;
    self.window = nil;
    self.tabView = nil;
    self.dropZone = nil;
    self.modsTable = nil;
}

- (void)openMainWindow:(id)sender {
    (void)sender;
    [self ensureWindowCreated];
    [self reloadWindowUI];
    [NSApp activateIgnoringOtherApps:YES];
    [self.window makeKeyAndOrderFront:nil];
}

- (void)refreshButtonAction:(id)sender {
    (void)sender;
    [self refreshSdStateAsyncWithMessage:[self tr:"Список обновлён." en:"List refreshed."]];
}

- (void)cleanJunkAction:(id)sender {
    (void)sender;
    if (!_sd.valid() || _busy) return;
    _busy = YES;
    std::string sdPath = _sd.mount_path;
    self.statusMessage = [self tr:"Очистка macOS-мусора (._*, .DS_Store, .Spotlight-V100)..."
                               en:"Cleaning macOS junk (._*, .DS_Store, .Spotlight-V100)..."];
    [self reloadWindowUI];

    dispatch_async(_workerQueue, ^{
        switchkit::CleanReport rep = switchkit::clean_macos_junk(sdPath);
        dispatch_async(dispatch_get_main_queue(), ^{
            self->_busy = NO;
            if (!rep.error.empty()) {
                self.statusMessage = [NSString stringWithUTF8String:rep.error.c_str()];
            } else {
                self.statusMessage = [NSString stringWithFormat:[self tr:"Очищено файлов: %zu, папок: %zu (освобождено %@)"
                                                                        en:"Cleaned files: %zu, folders: %zu (freed %@)"],
                                      rep.files_removed, rep.dirs_removed, format_size(rep.bytes_freed, self->_lang)];
            }
            [self reloadWindowUI];
        });
    });
}

- (void)ejectSdAction:(id)sender {
    (void)sender;
    if (!_sd.valid() || _busy) return;
    _busy = YES;
    std::string sdPath = _sd.mount_path;
    self.statusMessage = [self tr:"Очистка ._* и безопасное извлечение SD..."
                               en:"Cleaning ._* and safely ejecting SD..."];
    [self reloadWindowUI];

    dispatch_async(_workerQueue, ^{
        std::string err;
        bool ok = switchkit::eject_volume(sdPath, err);
        dispatch_async(dispatch_get_main_queue(), ^{
            self->_busy = NO;
            NSString* msg = ok
                ? [self tr:"SD очищена от ._* и безопасно извлечена." en:"SD cleaned and safely ejected."]
                : [NSString stringWithUTF8String:err.c_str()];
            [self refreshSdStateAsyncWithMessage:msg];
        });
    });
}

- (void)updateTitleDbAction:(id)sender {
    (void)sender;
    if (_busy) return;
    _busy = YES;
    self.statusMessage = [self tr:"Загрузка актуальной базы TitleDB (US.en.json)..."
                               en:"Downloading TitleDB (US.en.json)..."];
    [self reloadWindowUI];

    dispatch_async(_workerQueue, ^{
        std::string err;
        bool ok = self->_titleDb.update_from_network(switchkit::default_titledb_cache_path(), err);
        dispatch_async(dispatch_get_main_queue(), ^{
            self->_busy = NO;
            NSString* msg = ok
                ? [NSString stringWithFormat:[self tr:"TitleDB обновлена: %zu записей."
                                                      en:"TitleDB updated: %zu entries."], self->_titleDb.size()]
                : [NSString stringWithUTF8String:err.c_str()];
            [self refreshSdStateAsyncWithMessage:msg];
        });
    });
}

- (void)toggleAutostartAction:(id)sender {
    (void)sender;
    set_autostart(!is_autostart_enabled());
}

- (void)quitAction:(id)sender {
    (void)sender;
    [NSApp terminate:nil];
}

- (void)pickAndInstallMod:(id)sender {
    (void)sender;
    if (!_sd.valid() || _busy) return;
    NSOpenPanel* panel = [NSOpenPanel openPanel];
    panel.canChooseFiles = YES;
    panel.canChooseDirectories = YES;
    panel.allowsMultipleSelection = YES;
    panel.message = [self tr:"Выбери папку или архив (.zip, .7z, .rar) с модом / русификатором"
                          en:"Choose mod folder or archive (.zip, .7z, .rar)"];
    if ([panel runModal] == NSModalResponseOK) {
        NSMutableArray<NSString*>* paths = [NSMutableArray array];
        for (NSURL* u in panel.URLs) {
            if (u.path.length > 0) [paths addObject:u.path];
        }
        [self dropZoneDidReceivePaths:paths];
    }
}

- (void)dropZoneDidReceivePaths:(NSArray<NSString*>*)paths {
    if (!_sd.valid() || _busy || paths.count == 0) return;
    _busy = YES;
    std::string sdPath = _sd.mount_path;
    NSArray<NSString*>* copiedPaths = [paths copy];
    self.statusMessage = [self tr:"Распаковка и установка мода на SD (без ._*)..."
                               en:"Extracting and installing mod to SD (no ._*)..."];
    [self reloadWindowUI];

    dispatch_async(_workerQueue, ^{
        size_t totalFiles = 0;
        uint64_t totalBytes = 0;
        NSMutableArray<NSString*>* tids = [NSMutableArray array];
        std::string lastErr;

        for (NSString* p in copiedPaths) {
            switchkit::InstallReport rep = switchkit::install_mod_from_path(sdPath, p.UTF8String);
            if (!rep.ok()) {
                lastErr = rep.error;
                break;
            }
            totalFiles += rep.files_copied;
            totalBytes += rep.bytes_copied;
            for (const auto& t : rep.installed_tids) {
                [tids addObject:[NSString stringWithUTF8String:t.c_str()]];
            }
        }

        dispatch_async(dispatch_get_main_queue(), ^{
            self->_busy = NO;
            NSString* msg = lastErr.empty()
                ? [NSString stringWithFormat:[self tr:"Установлено (%@): %zu файлов (%@)"
                                                      en:"Installed (%@): %zu files (%@)"],
                   [tids componentsJoinedByString:@", "], totalFiles, format_size(totalBytes, self->_lang)]
                : [NSString stringWithUTF8String:lastErr.c_str()];
            [self refreshSdStateAsyncWithMessage:msg];
        });
    });
}

- (void)toggleModRow:(NSButton*)sender {
    NSInteger row = sender.tag;
    if (row < 0 || static_cast<size_t>(row) >= _mods.size() || !_sd.valid() || _busy) return;
    switchkit::ModEntry entry = _mods[static_cast<size_t>(row)];
    bool enable = (sender.state == NSControlStateValueOn);
    std::string sdPath = _sd.mount_path;
    _busy = YES;
    [self reloadWindowUI];

    dispatch_async(_workerQueue, ^{
        std::string err;
        bool ok = switchkit::toggle_mod(sdPath, entry, enable, err);
        dispatch_async(dispatch_get_main_queue(), ^{
            self->_busy = NO;
            NSString* msg = ok
                ? [NSString stringWithFormat:@"%s: %@", entry.display_name.c_str(),
                   enable ? [self tr:"включён" en:"enabled"] : [self tr:"выключен" en:"disabled"]]
                : [NSString stringWithUTF8String:err.c_str()];
            [self refreshSdStateAsyncWithMessage:msg];
        });
    });
}

- (NSInteger)numberOfRowsInTableView:(NSTableView*)tableView {
    (void)tableView;
    return static_cast<NSInteger>(_mods.size());
}

- (NSView*)tableView:(NSTableView*)tableView viewForTableColumn:(NSTableColumn*)tableColumn row:(NSInteger)row {
    if (row < 0 || static_cast<size_t>(row) >= _mods.size()) return nil;
    const switchkit::ModEntry& m = _mods[static_cast<size_t>(row)];
    NSString* colId = tableColumn.identifier;

    if ([colId isEqualToString:@"enabled"]) {
        NSButton* cb = [tableView makeViewWithIdentifier:@"cb" owner:self];
        if (!cb) {
            cb = [NSButton checkboxWithTitle:@"" target:self action:@selector(toggleModRow:)];
            cb.identifier = @"cb";
        }
        cb.tag = row;
        cb.state = m.enabled ? NSControlStateValueOn : NSControlStateValueOff;
        return cb;
    }

    NSTextField* tf = [tableView makeViewWithIdentifier:@"txt" owner:self];
    if (!tf) {
        tf = [NSTextField labelWithString:@""];
        tf.identifier = @"txt";
        tf.lineBreakMode = NSLineBreakByTruncatingTail;
    }

    if ([colId isEqualToString:@"name"]) {
        tf.stringValue = [NSString stringWithUTF8String:m.display_name.c_str()];
        tf.font = [NSFont systemFontOfSize:12.5];
    } else if ([colId isEqualToString:@"tid"]) {
        tf.stringValue = [NSString stringWithUTF8String:m.tid.c_str()];
        tf.font = [NSFont monospacedSystemFontOfSize:11.5 weight:NSFontWeightRegular];
    } else if ([colId isEqualToString:@"type"]) {
        tf.stringValue = mod_type_string(m, _lang);
        tf.font = [NSFont systemFontOfSize:12.0];
    } else if ([colId isEqualToString:@"size"]) {
        tf.stringValue = format_size(m.size_bytes, _lang);
        tf.font = [NSFont systemFontOfSize:12.0];
    }
    return tf;
}

- (void)tableViewSelectionDidChange:(NSNotification*)notification {
    (void)notification;
    NSInteger row = self.modsTable.selectedRow;
    BOOL validRow = (_sd.valid() && row >= 0 && static_cast<size_t>(row) < _mods.size());
    self.revealButton.enabled = validRow && !_busy;
    if (validRow) {
        const switchkit::ModEntry& m = _mods[static_cast<size_t>(row)];
        NSString* summary = m.summary.empty()
            ? [self tr:"пусто" en:"empty"]
            : [NSString stringWithUTF8String:m.summary.c_str()];
        self.footerLabel.stringValue = [NSString stringWithFormat:@"%s (%s): %@",
                                        m.display_name.c_str(), m.tid.c_str(), summary];
    }
}

- (void)revealModInFinder:(id)sender {
    (void)sender;
    NSInteger row = self.modsTable.selectedRow;
    if (row < 0 || static_cast<size_t>(row) >= _mods.size()) return;
    NSString* path = [NSString stringWithUTF8String:_mods[static_cast<size_t>(row)].path.c_str()];
    if (path.length == 0) return;
    [[NSWorkspace sharedWorkspace] activateFileViewerSelectingURLs:@[[NSURL fileURLWithPath:path]]];
}

@end

static void da_disk_callback(DADiskRef disk, void* context) {
    (void)disk;
    SwitchKitController* ctrl = (__bridge SwitchKitController*)context;
    [ctrl refreshSdStateAsyncWithMessage:nil];
}

int main(int argc, const char* argv[]) {
    (void)argc;
    (void)argv;
    @autoreleasepool {
        NSApplication* app = [NSApplication sharedApplication];
        [app setActivationPolicy:NSApplicationActivationPolicyAccessory];
        SwitchKitController* ctrl = [[SwitchKitController alloc] init];
        app.delegate = ctrl;
        [app run];
    }
    return 0;
}
