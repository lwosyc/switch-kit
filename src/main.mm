#import <Cocoa/Cocoa.h>
#import <DiskArbitration/DiskArbitration.h>

#include "album_core.hpp"
#include "audio_bridge.hpp"
#include "i18n.hpp"
#include "oc_core.hpp"
#include "save_vault.hpp"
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
@property (nonatomic, strong) NSMenuItem* audioMenuItem;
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

@property (nonatomic, strong) NSSegmentedControl* saveSourceSeg;
@property (nonatomic, strong) NSButton* saveBackupBtn;
@property (nonatomic, strong) NSButton* saveRestoreBtn;
@property (nonatomic, strong) NSButton* saveStardewBtn;
@property (nonatomic, strong) NSButton* saveOpenVaultBtn;
@property (nonatomic, strong) NSTableView* saveTable;
@property (nonatomic, strong) NSTextField* saveStatusLabel;

@property (nonatomic, strong) NSButton* albumSyncBtn;
@property (nonatomic, strong) NSButton* albumCopyBtn;
@property (nonatomic, strong) NSButton* albumRenameBtn;
@property (nonatomic, strong) NSButton* albumOpenBtn;
@property (nonatomic, strong) NSTableView* albumTable;
@property (nonatomic, strong) NSImageView* albumPreview;
@property (nonatomic, strong) NSTextField* albumStatusLabel;

@property (nonatomic, strong) NSSegmentedControl* audioModeSeg;
@property (nonatomic, strong) NSPopUpButton* audioDevicePopup;
@property (nonatomic, strong) NSButton* audioRefreshBtn;
@property (nonatomic, strong) NSTextField* audioIpField;
@property (nonatomic, strong) NSTextField* audioPortField;
@property (nonatomic, strong) NSSlider* audioGainSlider;
@property (nonatomic, strong) NSButton* audioToggleBtn;
@property (nonatomic, strong) NSLevelIndicator* audioLevelBar;
@property (nonatomic, strong) NSTextField* audioStatusLabel;
@property (nonatomic, strong) NSTimer* audioMeterTimer;

@property (nonatomic, strong) NSPopUpButton* ocModelPopup;
@property (nonatomic, strong) NSPopUpButton* ocFilePopup;
@property (nonatomic, strong) NSButton* ocAddButton;
@property (nonatomic, strong) NSButton* ocDeleteButton;
@property (nonatomic, strong) NSButton* ocSaveButton;
@property (nonatomic, strong) NSTableView* ocTable;
@property (nonatomic, strong) NSTextField* ocSelectedTitleLabel;
@property (nonatomic, strong) NSTextField* ocWarningLabel;
@property (nonatomic, strong) NSButton* ocPresetStockBtn;
@property (nonatomic, strong) NSButton* ocPresetBatteryBtn;
@property (nonatomic, strong) NSButton* ocPresetBalancedBtn;
@property (nonatomic, strong) NSButton* ocPreset60Btn;
@property (nonatomic, strong) NSButton* ocPresetMaxBtn;
@property (nonatomic, strong) NSTextField* ocHandheldLbl;
@property (nonatomic, strong) NSTextField* ocChargingLbl;
@property (nonatomic, strong) NSTextField* ocOfficialLbl;
@property (nonatomic, strong) NSTextField* ocDockedLbl;
@property (nonatomic, strong) NSPopUpButton* ocHhCpu;
@property (nonatomic, strong) NSPopUpButton* ocHhGpu;
@property (nonatomic, strong) NSPopUpButton* ocHhMem;
@property (nonatomic, strong) NSPopUpButton* ocChCpu;
@property (nonatomic, strong) NSPopUpButton* ocChGpu;
@property (nonatomic, strong) NSPopUpButton* ocChMem;
@property (nonatomic, strong) NSPopUpButton* ocOfCpu;
@property (nonatomic, strong) NSPopUpButton* ocOfGpu;
@property (nonatomic, strong) NSPopUpButton* ocOfMem;
@property (nonatomic, strong) NSPopUpButton* ocDkCpu;
@property (nonatomic, strong) NSPopUpButton* ocDkGpu;
@property (nonatomic, strong) NSPopUpButton* ocDkMem;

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
    switchkit::SwitchModel _switchModel;
    std::vector<switchkit::OcConfigFile> _ocFiles;
    size_t _selectedOcFileIdx;
    switchkit::OcConfig _ocConfig;
    std::string _ocLoadedSdPath;
    std::vector<switchkit::SaveEntry> _sdSaves;
    std::vector<switchkit::SaveEntry> _vaultSaves;
    std::unordered_map<std::string, std::string> _albumHashMap;
    std::vector<switchkit::AlbumItem> _albumItems;
    switchkit::AudioBridge _audioBridge;
    std::vector<switchkit::AudioInputDevice> _audioDevices;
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
    NSInteger modelRaw = [[NSUserDefaults standardUserDefaults] integerForKey:@"switchModel"];
    if (modelRaw >= 0 && modelRaw <= 3) {
        _switchModel = static_cast<switchkit::SwitchModel>(modelRaw);
    } else {
        _switchModel = switchkit::SwitchModel::MarikoV2;
    }
}

- (void)applicationDidFinishLaunching:(NSNotification*)notification {
    (void)notification;
    [self loadLanguagePreference];
    _workerQueue = dispatch_queue_create("local.kai.switchkit.worker", DISPATCH_QUEUE_SERIAL);
    _titleDb.load_cache(switchkit::default_titledb_cache_path());
    _albumHashMap = switchkit::load_album_hash_map(switchkit::default_album_map_path());

    [self setupMenuBar];
    [self setupDiskArbitration];
    [self refreshSdStateAsyncWithMessage:nil];
}

- (void)applicationWillTerminate:(NSNotification*)notification {
    (void)notification;
    _audioBridge.stop();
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

    self.audioMenuItem = [[NSMenuItem alloc] initWithTitle:@""
                                                    action:@selector(audioToggleAction:)
                                             keyEquivalent:@""];
    self.audioMenuItem.target = self;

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
    [self.menu addItem:self.audioMenuItem];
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
    self.audioMenuItem.title = _audioBridge.is_running()
        ? [self tr:"Звук Switch: ВКЛ (остановить)" en:"Switch Audio: ON (Stop)"]
        : [self tr:"Звук Switch: ВЫКЛ (запустить)" en:"Switch Audio: OFF (Start)"];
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
        std::vector<switchkit::OcConfigFile> ocFiles;
        switchkit::OcConfig ocCfg;
        std::string ocErr;
        std::vector<switchkit::SaveEntry> sdSaves;
        std::vector<switchkit::SaveEntry> vaultSaves = switchkit::scan_vault_snapshots(switchkit::default_save_vault_root());
        std::vector<switchkit::AlbumItem> albumItems;
        auto hmapCopy = self->_albumHashMap;
        if (sd.valid()) {
            mods = switchkit::scan_mods(sd.mount_path, self->_titleDb);
            ocFiles = switchkit::detect_oc_configs(sd.mount_path);
            if (!ocFiles.empty()) {
                ocCfg = switchkit::load_oc_config(ocFiles[0].path, self->_titleDb, ocErr);
            }
            sdSaves = switchkit::scan_jksv_backups(sd.mount_path);
            albumItems = switchkit::scan_album_media(sd.mount_path, hmapCopy);
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            self->_sd = std::move(sd);
            self->_mods = std::move(mods);
            self->_sdSaves = std::move(sdSaves);
            self->_vaultSaves = std::move(vaultSaves);
            self->_albumItems = std::move(albumItems);
            if (!self->_sd.valid()) {
                self->_ocFiles.clear();
                self->_ocConfig = switchkit::OcConfig{};
                self->_selectedOcFileIdx = 0;
                self->_ocLoadedSdPath.clear();
            } else if (self->_ocLoadedSdPath != self->_sd.mount_path || self->_ocFiles.size() != ocFiles.size()) {
                self->_ocFiles = std::move(ocFiles);
                self->_selectedOcFileIdx = 0;
                self->_ocConfig = std::move(ocCfg);
                self->_ocLoadedSdPath = self->_sd.mount_path;
            }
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

    // Tab 2: Saves (JKSV)
    NSTabViewItem* saveTab = [[NSTabViewItem alloc] initWithIdentifier:@"jksv"];
    [self buildSaveTabView:saveTab.view];
    [self.tabView addTabViewItem:saveTab];

    // Tab 3: Album
    NSTabViewItem* albumTab = [[NSTabViewItem alloc] initWithIdentifier:@"album"];
    [self buildAlbumTabView:albumTab.view];
    [self.tabView addTabViewItem:albumTab];

    NSTabViewItem* ocTab = [[NSTabViewItem alloc] initWithIdentifier:@"oc"];
    [self buildOcTabView:ocTab.view];
    [self.tabView addTabViewItem:ocTab];

    NSTabViewItem* audioTab = [[NSTabViewItem alloc] initWithIdentifier:@"audio"];
    [self buildAudioTabView:audioTab.view];
    [self.tabView addTabViewItem:audioTab];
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

    if (self.saveBackupBtn) {
        [self.saveSourceSeg setLabel:[self tr:"На SD (JKSV)" en:"On SD (JKSV)"] forSegment:0];
        [self.saveSourceSeg setLabel:[self tr:"В архиве Mac" en:"Mac Vault"] forSegment:1];
        self.saveBackupBtn.title = [self tr:"Бэкап всех на Mac" en:"Backup All to Mac"];
        self.saveRestoreBtn.title = [self tr:"Восстановить на SD" en:"Restore to SD"];
        self.saveStardewBtn.title = [self tr:"Stardew PC→JKSV..." en:"Stardew PC→JKSV..."];
        self.saveOpenVaultBtn.title = [self tr:"Открыть Vault" en:"Open Vault"];
        NSArray<NSTableColumn*>* sCols = self.saveTable.tableColumns;
        if (sCols.count >= 4) {
            sCols[0].title = [self tr:"Игра" en:"Game"];
            sCols[1].title = [self tr:"Бэкап" en:"Backup"];
            sCols[2].title = [self tr:"Размер" en:"Size"];
            sCols[3].title = [self tr:"Дата" en:"Modified"];
        }
        [self reloadSaveUI];
    }

    if (self.albumSyncBtn) {
        self.albumSyncBtn.title = [self tr:"Синхронизировать в Pictures" en:"Sync to Pictures"];
        self.albumCopyBtn.title = [self tr:"Копировать в буфер" en:"Copy to Clipboard"];
        self.albumRenameBtn.title = [self tr:"Задать имя игры..." en:"Set Game Name..."];
        self.albumOpenBtn.title = [self tr:"Открыть папку" en:"Open Folder"];
        NSArray<NSTableColumn*>* aCols = self.albumTable.tableColumns;
        if (aCols.count >= 4) {
            aCols[0].title = [self tr:"Дата" en:"Date"];
            aCols[1].title = [self tr:"Игра" en:"Game"];
            aCols[2].title = [self tr:"Тип" en:"Type"];
            aCols[3].title = [self tr:"Размер" en:"Size"];
        }
        [self reloadAlbumUI];
    }

    if (self.ocAddButton) {
        self.ocAddButton.title = [self tr:"+ Добавить" en:"+ Add"];
        self.ocDeleteButton.title = [self tr:"Удалить" en:"Delete"];
        self.ocSaveButton.title = [self tr:"Сохранить" en:"Save"];
        self.ocPresetStockBtn.title = [self tr:"Сток" en:"Stock"];
        self.ocPresetBatteryBtn.title = [self tr:"Батарея" en:"Battery"];
        self.ocPresetBalancedBtn.title = [self tr:"Баланс" en:"Balanced"];
        self.ocPreset60Btn.title = @"60 FPS";
        self.ocPresetMaxBtn.title = [self tr:"Макс." en:"Max Safe"];
        self.ocHandheldLbl.stringValue = [self tr:"Портатив (CPU / GPU / RAM):" en:"Handheld (CPU / GPU / RAM):"];
        self.ocChargingLbl.stringValue = [self tr:"Зарядка (CPU / GPU / RAM):" en:"Charging (CPU / GPU / RAM):"];
        self.ocOfficialLbl.stringValue = [self tr:"Родная 15V (CPU / GPU / RAM):" en:"Official 15V (CPU / GPU / RAM):"];
        self.ocDockedLbl.stringValue = switchkit::model_supports_dock(_switchModel)
            ? [self tr:"Док (CPU / GPU / RAM):" en:"Docked (CPU / GPU / RAM):"]
            : [self tr:"Док (недоступен на Lite):" en:"Docked (N/A on Lite):"];
        NSArray<NSTableColumn*>* ocCols = self.ocTable.tableColumns;
        if (ocCols.count >= 3) {
            ocCols[0].title = [self tr:"Игра" en:"Game"];
            ocCols[1].title = [self tr:"Портатив" en:"Handheld"];
            ocCols[2].title = [self tr:"Док" en:"Docked"];
        }
        [self reloadOcUI];
    }

    if (self.audioToggleBtn) {
        [self.audioModeSeg setLabel:[self tr:"USB / Line-In (CoreAudio)" en:"USB / Line-In (CoreAudio)"] forSegment:0];
        [self.audioModeSeg setLabel:[self tr:"SysDVR Audio (TCP Wi-Fi)" en:"SysDVR Audio (TCP Wi-Fi)"] forSegment:1];
        self.audioRefreshBtn.title = [self tr:"Обновить устройства" en:"Refresh Devices"];
        [self reloadAudioUI];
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

    [self.modsTable reloadData];
    NSInteger sel = self.modsTable.selectedRow;
    self.revealButton.enabled = (_sd.valid() && !_busy && sel >= 0 && static_cast<size_t>(sel) < _mods.size());
    [self reloadSaveUI];
    [self reloadAlbumUI];
    [self reloadOcUI];
    [self reloadAudioUI];
}

- (void)windowWillClose:(NSNotification*)notification {
    (void)notification;
    [self.audioMeterTimer invalidate];
    self.audioMeterTimer = nil;
    self.window = nil;
    self.tabView = nil;
    self.dropZone = nil;
    self.modsTable = nil;
    self.saveTable = nil;
    self.albumTable = nil;
    self.albumPreview = nil;
    self.ocTable = nil;
    self.audioToggleBtn = nil;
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

- (void)buildSaveTabView:(NSView*)root {
    self.saveSourceSeg = [NSSegmentedControl segmentedControlWithLabels:@[@"SD", @"Mac"]
                                                           trackingMode:NSSegmentSwitchTrackingSelectOne
                                                                 target:self
                                                                 action:@selector(saveSourceChanged:)];
    self.saveSourceSeg.selectedSegment = 0;
    self.saveSourceSeg.translatesAutoresizingMaskIntoConstraints = NO;

    self.saveBackupBtn = [NSButton buttonWithTitle:@"" target:self action:@selector(saveBackupAll:)];
    self.saveRestoreBtn = [NSButton buttonWithTitle:@"" target:self action:@selector(saveRestoreSelected:)];
    self.saveStardewBtn = [NSButton buttonWithTitle:@"" target:self action:@selector(saveConvertStardew:)];
    self.saveOpenVaultBtn = [NSButton buttonWithTitle:@"" target:self action:@selector(saveOpenVaultFinder:)];
    for (NSButton* b in @[self.saveBackupBtn, self.saveRestoreBtn, self.saveStardewBtn, self.saveOpenVaultBtn]) {
        b.translatesAutoresizingMaskIntoConstraints = NO;
    }

    NSScrollView* scroll = [[NSScrollView alloc] initWithFrame:NSZeroRect];
    scroll.hasVerticalScroller = YES;
    scroll.borderType = NSBezelBorder;
    scroll.translatesAutoresizingMaskIntoConstraints = NO;

    self.saveTable = [[NSTableView alloc] initWithFrame:NSZeroRect];
    self.saveTable.dataSource = self;
    self.saveTable.delegate = self;
    self.saveTable.usesAlternatingRowBackgroundColors = YES;
    self.saveTable.rowHeight = 22.0;

    NSTableColumn* cGame = [[NSTableColumn alloc] initWithIdentifier:@"sv_game"];
    cGame.width = 180.0;
    NSTableColumn* cBak = [[NSTableColumn alloc] initWithIdentifier:@"sv_bak"];
    cBak.width = 260.0;
    NSTableColumn* cSize = [[NSTableColumn alloc] initWithIdentifier:@"sv_size"];
    cSize.width = 80.0;
    NSTableColumn* cDate = [[NSTableColumn alloc] initWithIdentifier:@"sv_date"];
    cDate.width = 130.0;
    [self.saveTable addTableColumn:cGame];
    [self.saveTable addTableColumn:cBak];
    [self.saveTable addTableColumn:cSize];
    [self.saveTable addTableColumn:cDate];
    scroll.documentView = self.saveTable;

    self.saveStatusLabel = [NSTextField labelWithString:@""];
    self.saveStatusLabel.font = [NSFont systemFontOfSize:11.5];
    self.saveStatusLabel.textColor = [NSColor secondaryLabelColor];
    self.saveStatusLabel.lineBreakMode = NSLineBreakByTruncatingTail;
    self.saveStatusLabel.translatesAutoresizingMaskIntoConstraints = NO;

    [root addSubview:self.saveSourceSeg];
    [root addSubview:self.saveBackupBtn];
    [root addSubview:self.saveRestoreBtn];
    [root addSubview:self.saveStardewBtn];
    [root addSubview:self.saveOpenVaultBtn];
    [root addSubview:scroll];
    [root addSubview:self.saveStatusLabel];

    [NSLayoutConstraint activateConstraints:@[
        [self.saveSourceSeg.topAnchor constraintEqualToAnchor:root.topAnchor constant:12.0],
        [self.saveSourceSeg.leadingAnchor constraintEqualToAnchor:root.leadingAnchor constant:14.0],

        [self.saveOpenVaultBtn.centerYAnchor constraintEqualToAnchor:self.saveSourceSeg.centerYAnchor],
        [self.saveOpenVaultBtn.trailingAnchor constraintEqualToAnchor:root.trailingAnchor constant:-14.0],

        [self.saveBackupBtn.topAnchor constraintEqualToAnchor:self.saveSourceSeg.bottomAnchor constant:10.0],
        [self.saveBackupBtn.leadingAnchor constraintEqualToAnchor:root.leadingAnchor constant:14.0],

        [self.saveRestoreBtn.centerYAnchor constraintEqualToAnchor:self.saveBackupBtn.centerYAnchor],
        [self.saveRestoreBtn.leadingAnchor constraintEqualToAnchor:self.saveBackupBtn.trailingAnchor constant:8.0],

        [self.saveStardewBtn.centerYAnchor constraintEqualToAnchor:self.saveBackupBtn.centerYAnchor],
        [self.saveStardewBtn.trailingAnchor constraintEqualToAnchor:root.trailingAnchor constant:-14.0],

        [scroll.topAnchor constraintEqualToAnchor:self.saveBackupBtn.bottomAnchor constant:10.0],
        [scroll.leadingAnchor constraintEqualToAnchor:root.leadingAnchor constant:14.0],
        [scroll.trailingAnchor constraintEqualToAnchor:root.trailingAnchor constant:-14.0],
        [scroll.bottomAnchor constraintEqualToAnchor:self.saveStatusLabel.topAnchor constant:-8.0],

        [self.saveStatusLabel.leadingAnchor constraintEqualToAnchor:root.leadingAnchor constant:14.0],
        [self.saveStatusLabel.trailingAnchor constraintEqualToAnchor:root.trailingAnchor constant:-14.0],
        [self.saveStatusLabel.bottomAnchor constraintEqualToAnchor:root.bottomAnchor constant:-10.0],
    ]];
}

- (const std::vector<switchkit::SaveEntry>&)activeSaveList {
    return (self.saveSourceSeg && self.saveSourceSeg.selectedSegment == 1) ? _vaultSaves : _sdSaves;
}

- (void)reloadSaveUI {
    if (!self.saveTable) return;
    BOOL onVault = (self.saveSourceSeg.selectedSegment == 1);
    self.saveBackupBtn.enabled = _sd.valid() && !_busy;
    self.saveStardewBtn.enabled = _sd.valid() && !_busy;
    NSInteger sel = self.saveTable.selectedRow;
    const auto& list = [self activeSaveList];
    self.saveRestoreBtn.enabled = (onVault && _sd.valid() && !_busy && sel >= 0 && static_cast<size_t>(sel) < list.size());

    if (self.saveStatusLabel.stringValue.length == 0) {
        self.saveStatusLabel.stringValue = [NSString stringWithFormat:[self tr:"На SD (JKSV): %zu  |  В архиве Mac: %zu"
                                                                            en:"On SD (JKSV): %zu  |  In Mac Vault: %zu"],
                                            _sdSaves.size(), _vaultSaves.size()];
    }
    [self.saveTable reloadData];
}

- (void)saveSourceChanged:(id)sender {
    (void)sender;
    self.saveStatusLabel.stringValue = @"";
    [self reloadSaveUI];
}

- (void)saveBackupAll:(id)sender {
    (void)sender;
    if (!_sd.valid() || _busy) return;
    _busy = YES;
    std::string sdPath = _sd.mount_path;
    self.saveStatusLabel.stringValue = [self tr:"Резервное копирование JKSV/ в архив Mac..."
                                             en:"Backing up JKSV/ to Mac Vault..."];
    [self reloadSaveUI];

    dispatch_async(_workerQueue, ^{
        switchkit::VaultSyncReport rep = switchkit::backup_jksv_to_vault(sdPath, switchkit::default_save_vault_root());
        dispatch_async(dispatch_get_main_queue(), ^{
            self->_busy = NO;
            self.saveStatusLabel.stringValue = rep.error.empty()
                ? [NSString stringWithFormat:[self tr:"Скопировано: %zu (%@), пропущено дублей: %zu"
                                                      en:"Copied: %zu (%@), skipped existing: %zu"],
                   rep.copied, format_size(rep.bytes_copied, self->_lang), rep.skipped]
                : [NSString stringWithUTF8String:rep.error.c_str()];
            [self refreshSdStateAsyncWithMessage:nil];
        });
    });
}

- (void)saveRestoreSelected:(id)sender {
    (void)sender;
    if (!_sd.valid() || _busy || self.saveSourceSeg.selectedSegment != 1) return;
    NSInteger row = self.saveTable.selectedRow;
    if (row < 0 || static_cast<size_t>(row) >= _vaultSaves.size()) return;
    switchkit::SaveEntry entry = _vaultSaves[static_cast<size_t>(row)];
    std::string sdPath = _sd.mount_path;
    _busy = YES;
    [self reloadSaveUI];

    dispatch_async(_workerQueue, ^{
        std::string outPath, err;
        bool ok = switchkit::restore_snapshot_to_sd(entry.path, sdPath, entry.game_name, outPath, err);
        dispatch_async(dispatch_get_main_queue(), ^{
            self->_busy = NO;
            self.saveStatusLabel.stringValue = ok
                ? [NSString stringWithFormat:[self tr:"Восстановлено на SD: %s" en:"Restored to SD: %s"],
                   outPath.c_str()]
                : [NSString stringWithUTF8String:err.c_str()];
            [self refreshSdStateAsyncWithMessage:nil];
        });
    });
}

- (void)saveConvertStardew:(id)sender {
    (void)sender;
    if (!_sd.valid() || _busy) return;
    NSOpenPanel* panel = [NSOpenPanel openPanel];
    panel.canChooseFiles = NO;
    panel.canChooseDirectories = YES;
    panel.allowsMultipleSelection = NO;
    panel.message = [self tr:"Выбери папку фермы Stardew Valley (с файлом SaveGameInfo)"
                          en:"Choose Stardew Valley farm folder (containing SaveGameInfo)"];
    if ([panel runModal] != NSModalResponseOK || panel.URLs.count == 0) return;

    std::string pcDir = panel.URLs.firstObject.path.UTF8String;
    std::string sdPath = _sd.mount_path;
    _busy = YES;
    self.saveStatusLabel.stringValue = [self tr:"Конвертация сейва Stardew Valley для JKSV..."
                                             en:"Converting Stardew Valley save for JKSV..."];
    [self reloadSaveUI];

    dispatch_async(_workerQueue, ^{
        std::string outZip, err;
        bool ok = switchkit::convert_stardew_pc_to_jksv(pcDir, sdPath, outZip, err);
        dispatch_async(dispatch_get_main_queue(), ^{
            self->_busy = NO;
            self.saveStatusLabel.stringValue = ok
                ? [NSString stringWithFormat:[self tr:"Готово для JKSV: %s" en:"Ready for JKSV: %s"],
                   outZip.c_str()]
                : [NSString stringWithUTF8String:err.c_str()];
            [self refreshSdStateAsyncWithMessage:nil];
        });
    });
}

- (void)saveOpenVaultFinder:(id)sender {
    (void)sender;
    std::string root = switchkit::default_save_vault_root();
    NSString* nsRoot = [NSString stringWithUTF8String:root.c_str()];
    [[NSFileManager defaultManager] createDirectoryAtPath:nsRoot
                              withIntermediateDirectories:YES
                                               attributes:nil
                                                    error:nil];
    [[NSWorkspace sharedWorkspace] openURL:[NSURL fileURLWithPath:nsRoot]];
}

- (void)buildAlbumTabView:(NSView*)root {
    self.albumSyncBtn = [NSButton buttonWithTitle:@"" target:self action:@selector(albumSyncAll:)];
    self.albumCopyBtn = [NSButton buttonWithTitle:@"" target:self action:@selector(albumCopyToClipboard:)];
    self.albumRenameBtn = [NSButton buttonWithTitle:@"" target:self action:@selector(albumRenameGame:)];
    self.albumOpenBtn = [NSButton buttonWithTitle:@"" target:self action:@selector(albumOpenFinder:)];
    for (NSButton* b in @[self.albumSyncBtn, self.albumCopyBtn, self.albumRenameBtn, self.albumOpenBtn]) {
        b.translatesAutoresizingMaskIntoConstraints = NO;
    }

    NSScrollView* scroll = [[NSScrollView alloc] initWithFrame:NSZeroRect];
    scroll.hasVerticalScroller = YES;
    scroll.borderType = NSBezelBorder;
    scroll.translatesAutoresizingMaskIntoConstraints = NO;

    self.albumTable = [[NSTableView alloc] initWithFrame:NSZeroRect];
    self.albumTable.dataSource = self;
    self.albumTable.delegate = self;
    self.albumTable.usesAlternatingRowBackgroundColors = YES;
    self.albumTable.rowHeight = 22.0;

    NSTableColumn* cDate = [[NSTableColumn alloc] initWithIdentifier:@"al_date"];
    cDate.width = 125.0;
    NSTableColumn* cGame = [[NSTableColumn alloc] initWithIdentifier:@"al_game"];
    cGame.width = 135.0;
    NSTableColumn* cType = [[NSTableColumn alloc] initWithIdentifier:@"al_type"];
    cType.width = 50.0;
    NSTableColumn* cSize = [[NSTableColumn alloc] initWithIdentifier:@"al_size"];
    cSize.width = 65.0;
    [self.albumTable addTableColumn:cDate];
    [self.albumTable addTableColumn:cGame];
    [self.albumTable addTableColumn:cType];
    [self.albumTable addTableColumn:cSize];
    scroll.documentView = self.albumTable;

    self.albumPreview = [[NSImageView alloc] initWithFrame:NSZeroRect];
    self.albumPreview.imageScaling = NSImageScaleProportionallyUpOrDown;
    self.albumPreview.imageFrameStyle = NSImageFrameGrayBezel;
    self.albumPreview.translatesAutoresizingMaskIntoConstraints = NO;

    self.albumStatusLabel = [NSTextField labelWithString:@""];
    self.albumStatusLabel.font = [NSFont systemFontOfSize:11.5];
    self.albumStatusLabel.textColor = [NSColor secondaryLabelColor];
    self.albumStatusLabel.lineBreakMode = NSLineBreakByTruncatingTail;
    self.albumStatusLabel.translatesAutoresizingMaskIntoConstraints = NO;

    [root addSubview:self.albumSyncBtn];
    [root addSubview:self.albumCopyBtn];
    [root addSubview:self.albumRenameBtn];
    [root addSubview:self.albumOpenBtn];
    [root addSubview:scroll];
    [root addSubview:self.albumPreview];
    [root addSubview:self.albumStatusLabel];

    [NSLayoutConstraint activateConstraints:@[
        [self.albumSyncBtn.topAnchor constraintEqualToAnchor:root.topAnchor constant:12.0],
        [self.albumSyncBtn.leadingAnchor constraintEqualToAnchor:root.leadingAnchor constant:14.0],

        [self.albumCopyBtn.centerYAnchor constraintEqualToAnchor:self.albumSyncBtn.centerYAnchor],
        [self.albumCopyBtn.leadingAnchor constraintEqualToAnchor:self.albumSyncBtn.trailingAnchor constant:8.0],

        [self.albumRenameBtn.centerYAnchor constraintEqualToAnchor:self.albumSyncBtn.centerYAnchor],
        [self.albumRenameBtn.leadingAnchor constraintEqualToAnchor:self.albumCopyBtn.trailingAnchor constant:8.0],

        [self.albumOpenBtn.centerYAnchor constraintEqualToAnchor:self.albumSyncBtn.centerYAnchor],
        [self.albumOpenBtn.trailingAnchor constraintEqualToAnchor:root.trailingAnchor constant:-14.0],

        [scroll.topAnchor constraintEqualToAnchor:self.albumSyncBtn.bottomAnchor constant:10.0],
        [scroll.leadingAnchor constraintEqualToAnchor:root.leadingAnchor constant:14.0],
        [scroll.bottomAnchor constraintEqualToAnchor:self.albumStatusLabel.topAnchor constant:-8.0],
        [scroll.widthAnchor constraintEqualToConstant:400.0],

        [self.albumPreview.topAnchor constraintEqualToAnchor:scroll.topAnchor],
        [self.albumPreview.leadingAnchor constraintEqualToAnchor:scroll.trailingAnchor constant:12.0],
        [self.albumPreview.trailingAnchor constraintEqualToAnchor:root.trailingAnchor constant:-14.0],
        [self.albumPreview.bottomAnchor constraintEqualToAnchor:scroll.bottomAnchor],

        [self.albumStatusLabel.leadingAnchor constraintEqualToAnchor:root.leadingAnchor constant:14.0],
        [self.albumStatusLabel.trailingAnchor constraintEqualToAnchor:root.trailingAnchor constant:-14.0],
        [self.albumStatusLabel.bottomAnchor constraintEqualToAnchor:root.bottomAnchor constant:-10.0],
    ]];
}

- (void)reloadAlbumUI {
    if (!self.albumTable) return;
    self.albumSyncBtn.enabled = _sd.valid() && !_albumItems.empty() && !_busy;
    NSInteger sel = self.albumTable.selectedRow;
    BOOL validSel = (sel >= 0 && static_cast<size_t>(sel) < _albumItems.size());
    self.albumCopyBtn.enabled = validSel && !_albumItems[static_cast<size_t>(sel)].is_video;
    self.albumRenameBtn.enabled = validSel && !_albumItems[static_cast<size_t>(sel)].game_hash.empty();

    if (self.albumStatusLabel.stringValue.length == 0) {
        self.albumStatusLabel.stringValue = [NSString stringWithFormat:[self tr:"Найдено медиафайлов (emuMMC + sysMMC): %zu"
                                                                             en:"Media items found (emuMMC + sysMMC): %zu"],
                                             _albumItems.size()];
    }
    [self.albumTable reloadData];
    [self updateAlbumPreview];
}

- (void)updateAlbumPreview {
    if (!self.albumPreview) return;
    NSInteger sel = self.albumTable.selectedRow;
    if (sel < 0 || static_cast<size_t>(sel) >= _albumItems.size()) {
        self.albumPreview.image = nil;
        return;
    }
    const switchkit::AlbumItem& it = _albumItems[static_cast<size_t>(sel)];
    self.albumCopyBtn.enabled = !it.is_video;
    self.albumRenameBtn.enabled = !it.game_hash.empty();
    if (it.is_video) {
        self.albumPreview.image = nil;
        self.albumStatusLabel.stringValue = [NSString stringWithFormat:@"MP4: %s (%@)",
                                             it.filename.c_str(), format_size(it.size_bytes, _lang)];
    } else {
        NSString* p = [NSString stringWithUTF8String:it.path.c_str()];
        self.albumPreview.image = [[NSImage alloc] initWithContentsOfFile:p];
    }
}

- (void)albumSyncAll:(id)sender {
    (void)sender;
    if (!_sd.valid() || _albumItems.empty() || _busy) return;
    _busy = YES;
    auto itemsCopy = _albumItems;
    self.albumStatusLabel.stringValue = [self tr:"Синхронизация альбома в ~/Pictures/Switch..."
                                              en:"Syncing album to ~/Pictures/Switch..."];
    [self reloadAlbumUI];

    dispatch_async(_workerQueue, ^{
        switchkit::AlbumSyncReport rep = switchkit::sync_album_to_mac(itemsCopy, switchkit::default_album_dest_root());
        dispatch_async(dispatch_get_main_queue(), ^{
            self->_busy = NO;
            self.albumStatusLabel.stringValue = rep.error.empty()
                ? [NSString stringWithFormat:[self tr:"Выгружено: %zu (%@), пропущено: %zu"
                                                      en:"Synced: %zu (%@), skipped existing: %zu"],
                   rep.copied, format_size(rep.bytes_copied, self->_lang), rep.skipped]
                : [NSString stringWithUTF8String:rep.error.c_str()];
            [self reloadAlbumUI];
        });
    });
}

- (void)albumCopyToClipboard:(id)sender {
    (void)sender;
    NSInteger sel = self.albumTable.selectedRow;
    if (sel < 0 || static_cast<size_t>(sel) >= _albumItems.size()) return;
    const switchkit::AlbumItem& it = _albumItems[static_cast<size_t>(sel)];
    if (it.is_video) return;
    NSImage* img = [[NSImage alloc] initWithContentsOfFile:[NSString stringWithUTF8String:it.path.c_str()]];
    if (!img) return;
    NSPasteboard* pb = [NSPasteboard generalPasteboard];
    [pb clearContents];
    [pb writeObjects:@[img]];
    self.albumStatusLabel.stringValue = [self tr:"Скриншот скопирован в буфер обмена."
                                              en:"Screenshot copied to clipboard."];
}

- (void)albumRenameGame:(id)sender {
    (void)sender;
    NSInteger sel = self.albumTable.selectedRow;
    if (sel < 0 || static_cast<size_t>(sel) >= _albumItems.size()) return;
    const switchkit::AlbumItem& it = _albumItems[static_cast<size_t>(sel)];
    if (it.game_hash.empty()) return;

    NSAlert* alert = [[NSAlert alloc] init];
    alert.messageText = [self tr:"Имя игры для хеша альбома" en:"Game Name for Album Hash"];
    alert.informativeText = [NSString stringWithFormat:@"%s (%s)",
                             [self tr:"Хеш:" en:"Hash:"].UTF8String, it.game_hash.c_str()];
    [alert addButtonWithTitle:[self tr:"Сохранить" en:"Save"]];
    [alert addButtonWithTitle:[self tr:"Отмена" en:"Cancel"]];

    NSTextField* input = [[NSTextField alloc] initWithFrame:NSMakeRect(0, 0, 260, 24)];
    input.stringValue = [NSString stringWithUTF8String:it.game_label.c_str()];
    alert.accessoryView = input;

    if ([alert runModal] != NSAlertFirstButtonReturn) return;
    std::string newName = input.stringValue.UTF8String;
    if (newName.empty()) return;

    _albumHashMap[it.game_hash] = newName;
    switchkit::save_album_hash_map(switchkit::default_album_map_path(), _albumHashMap);
    [self refreshSdStateAsyncWithMessage:nil];
}

- (void)albumOpenFinder:(id)sender {
    (void)sender;
    std::string root = switchkit::default_album_dest_root();
    NSString* nsRoot = [NSString stringWithUTF8String:root.c_str()];
    [[NSFileManager defaultManager] createDirectoryAtPath:nsRoot
                              withIntermediateDirectories:YES
                                               attributes:nil
                                                    error:nil];
    [[NSWorkspace sharedWorkspace] openURL:[NSURL fileURLWithPath:nsRoot]];
}

- (void)buildAudioTabView:(NSView*)root {
    self.audioModeSeg = [NSSegmentedControl segmentedControlWithLabels:@[@"Line-In", @"SysDVR"]
                                                          trackingMode:NSSegmentSwitchTrackingSelectOne
                                                                target:self
                                                                action:@selector(audioModeChanged:)];
    self.audioModeSeg.selectedSegment = 0;
    self.audioModeSeg.translatesAutoresizingMaskIntoConstraints = NO;

    self.audioDevicePopup = [[NSPopUpButton alloc] initWithFrame:NSZeroRect pullsDown:NO];
    self.audioDevicePopup.translatesAutoresizingMaskIntoConstraints = NO;

    self.audioRefreshBtn = [NSButton buttonWithTitle:@"" target:self action:@selector(audioRefreshDevices:)];
    self.audioRefreshBtn.translatesAutoresizingMaskIntoConstraints = NO;

    self.audioIpField = [[NSTextField alloc] initWithFrame:NSZeroRect];
    self.audioIpField.placeholderString = @"192.168.1.7";
    self.audioIpField.stringValue = @"192.168.1.7";
    self.audioIpField.translatesAutoresizingMaskIntoConstraints = NO;

    self.audioPortField = [[NSTextField alloc] initWithFrame:NSZeroRect];
    self.audioPortField.placeholderString = @"9922";
    self.audioPortField.stringValue = @"9922";
    self.audioPortField.translatesAutoresizingMaskIntoConstraints = NO;

    self.audioGainSlider = [NSSlider sliderWithValue:1.0 minValue:0.0 maxValue:1.5 target:self action:@selector(audioGainChanged:)];
    self.audioGainSlider.translatesAutoresizingMaskIntoConstraints = NO;

    self.audioLevelBar = [[NSLevelIndicator alloc] initWithFrame:NSZeroRect];
    self.audioLevelBar.minValue = 0.0;
    self.audioLevelBar.maxValue = 1.0;
    self.audioLevelBar.warningValue = 0.7;
    self.audioLevelBar.criticalValue = 0.92;
    self.audioLevelBar.translatesAutoresizingMaskIntoConstraints = NO;

    self.audioToggleBtn = [NSButton buttonWithTitle:@"" target:self action:@selector(audioToggleAction:)];
    self.audioToggleBtn.bezelStyle = NSBezelStyleRounded;
    self.audioToggleBtn.translatesAutoresizingMaskIntoConstraints = NO;

    self.audioStatusLabel = [NSTextField wrappingLabelWithString:@""];
    self.audioStatusLabel.font = [NSFont systemFontOfSize:12.0];
    self.audioStatusLabel.textColor = [NSColor secondaryLabelColor];
    self.audioStatusLabel.translatesAutoresizingMaskIntoConstraints = NO;

    [root addSubview:self.audioModeSeg];
    [root addSubview:self.audioDevicePopup];
    [root addSubview:self.audioRefreshBtn];
    [root addSubview:self.audioIpField];
    [root addSubview:self.audioPortField];
    [root addSubview:self.audioGainSlider];
    [root addSubview:self.audioLevelBar];
    [root addSubview:self.audioToggleBtn];
    [root addSubview:self.audioStatusLabel];

    [NSLayoutConstraint activateConstraints:@[
        [self.audioModeSeg.topAnchor constraintEqualToAnchor:root.topAnchor constant:20.0],
        [self.audioModeSeg.leadingAnchor constraintEqualToAnchor:root.leadingAnchor constant:20.0],

        [self.audioDevicePopup.topAnchor constraintEqualToAnchor:self.audioModeSeg.bottomAnchor constant:16.0],
        [self.audioDevicePopup.leadingAnchor constraintEqualToAnchor:root.leadingAnchor constant:20.0],
        [self.audioDevicePopup.widthAnchor constraintEqualToConstant:340.0],

        [self.audioRefreshBtn.centerYAnchor constraintEqualToAnchor:self.audioDevicePopup.centerYAnchor],
        [self.audioRefreshBtn.leadingAnchor constraintEqualToAnchor:self.audioDevicePopup.trailingAnchor constant:10.0],

        [self.audioIpField.topAnchor constraintEqualToAnchor:self.audioDevicePopup.bottomAnchor constant:12.0],
        [self.audioIpField.leadingAnchor constraintEqualToAnchor:root.leadingAnchor constant:20.0],
        [self.audioIpField.widthAnchor constraintEqualToConstant:200.0],

        [self.audioPortField.centerYAnchor constraintEqualToAnchor:self.audioIpField.centerYAnchor],
        [self.audioPortField.leadingAnchor constraintEqualToAnchor:self.audioIpField.trailingAnchor constant:8.0],
        [self.audioPortField.widthAnchor constraintEqualToConstant:80.0],

        [self.audioGainSlider.topAnchor constraintEqualToAnchor:self.audioIpField.bottomAnchor constant:16.0],
        [self.audioGainSlider.leadingAnchor constraintEqualToAnchor:root.leadingAnchor constant:20.0],
        [self.audioGainSlider.widthAnchor constraintEqualToConstant:280.0],

        [self.audioLevelBar.topAnchor constraintEqualToAnchor:self.audioGainSlider.bottomAnchor constant:12.0],
        [self.audioLevelBar.leadingAnchor constraintEqualToAnchor:root.leadingAnchor constant:20.0],
        [self.audioLevelBar.widthAnchor constraintEqualToConstant:280.0],
        [self.audioLevelBar.heightAnchor constraintEqualToConstant:14.0],

        [self.audioToggleBtn.topAnchor constraintEqualToAnchor:self.audioLevelBar.bottomAnchor constant:18.0],
        [self.audioToggleBtn.leadingAnchor constraintEqualToAnchor:root.leadingAnchor constant:20.0],

        [self.audioStatusLabel.topAnchor constraintEqualToAnchor:self.audioToggleBtn.bottomAnchor constant:12.0],
        [self.audioStatusLabel.leadingAnchor constraintEqualToAnchor:root.leadingAnchor constant:20.0],
        [self.audioStatusLabel.trailingAnchor constraintEqualToAnchor:root.trailingAnchor constant:-20.0],
    ]];

    [self audioRefreshDevices:nil];
}

- (void)audioRefreshDevices:(id)sender {
    (void)sender;
    _audioDevices = switchkit::list_input_audio_devices();
    if (!self.audioDevicePopup) return;
    [self.audioDevicePopup removeAllItems];
    if (_audioDevices.empty()) {
        [self.audioDevicePopup addItemWithTitle:[self tr:"Аудиовходы не найдены" en:"No audio inputs found"]];
        self.audioDevicePopup.enabled = NO;
    } else {
        for (const auto& d : _audioDevices) {
            [self.audioDevicePopup addItemWithTitle:[NSString stringWithUTF8String:d.name.c_str()]];
        }
        self.audioDevicePopup.enabled = YES;
    }
}

- (void)audioModeChanged:(id)sender {
    (void)sender;
    [self reloadAudioUI];
}

- (void)audioGainChanged:(id)sender {
    (void)sender;
    _audioBridge.set_gain(self.audioGainSlider.floatValue);
}

- (void)reloadAudioUI {
    if (!self.audioToggleBtn) return;
    BOOL sysdvr = (self.audioModeSeg.selectedSegment == 1);
    self.audioDevicePopup.enabled = !sysdvr && !_audioBridge.is_running() && !_audioDevices.empty();
    self.audioRefreshBtn.enabled = !sysdvr && !_audioBridge.is_running();
    self.audioIpField.enabled = sysdvr && !_audioBridge.is_running();
    self.audioPortField.enabled = sysdvr && !_audioBridge.is_running();

    self.audioToggleBtn.title = _audioBridge.is_running()
        ? [self tr:"Остановить аудио-мост" en:"Stop Audio Bridge"]
        : [self tr:"Запустить аудио-мост" en:"Start Audio Bridge"];

    std::string st = _audioBridge.status_text();
    if (st.empty()) {
        self.audioStatusLabel.stringValue = [self tr:"Готов: выводит звук Switch в текущее устройство macOS (например, G435)."
                                                  en:"Ready: routes Switch audio to current macOS output (e.g. G435)."];
    } else {
        self.audioStatusLabel.stringValue = [NSString stringWithUTF8String:st.c_str()];
    }
    self.audioLevelBar.doubleValue = _audioBridge.peak_level();
}

- (void)audioToggleAction:(id)sender {
    (void)sender;
    if (_audioBridge.is_running()) {
        _audioBridge.stop();
        [self.audioMeterTimer invalidate];
        self.audioMeterTimer = nil;
        [self applyLanguageToMenu];
        [self reloadAudioUI];
        return;
    }

    std::string err;
    bool ok = false;
    BOOL sysdvr = (self.audioModeSeg && self.audioModeSeg.selectedSegment == 1);
    if (sysdvr) {
        std::string ip = self.audioIpField ? self.audioIpField.stringValue.UTF8String : "192.168.1.7";
        uint16_t port = self.audioPortField ? static_cast<uint16_t>(self.audioPortField.intValue) : 9922;
        if (port == 0) port = 9922;
        ok = _audioBridge.start_sysdvr_tcp(ip, port, _lang, err);
    } else {
        std::string uid;
        if (self.audioDevicePopup) {
            NSInteger idx = self.audioDevicePopup.indexOfSelectedItem;
            if (idx >= 0 && static_cast<size_t>(idx) < _audioDevices.size()) {
                uid = _audioDevices[static_cast<size_t>(idx)].uid;
            }
        }
        ok = _audioBridge.start_line_in(uid, _lang, err);
    }

    if (!ok && self.audioStatusLabel) {
        self.audioStatusLabel.stringValue = [NSString stringWithUTF8String:err.c_str()];
    } else if (ok && self.window && !self.audioMeterTimer) {
        self.audioMeterTimer = [NSTimer scheduledTimerWithTimeInterval:0.1
                                                                target:self
                                                              selector:@selector(audioMeterTick:)
                                                              userInfo:nil
                                                               repeats:YES];
    }
    [self applyLanguageToMenu];
    [self reloadAudioUI];
}

- (void)audioMeterTick:(NSTimer*)timer {
    (void)timer;
    if (!_audioBridge.is_running()) {
        [self.audioMeterTimer invalidate];
        self.audioMeterTimer = nil;
        [self applyLanguageToMenu];
        [self reloadAudioUI];
        return;
    }
    if (self.audioLevelBar) {
        self.audioLevelBar.doubleValue = _audioBridge.peak_level();
        std::string st = _audioBridge.status_text();
        if (!st.empty()) {
            self.audioStatusLabel.stringValue = [NSString stringWithUTF8String:st.c_str()];
        }
    }
}

- (NSPopUpButton*)makeClockPopup {
    NSPopUpButton* pop = [[NSPopUpButton alloc] initWithFrame:NSZeroRect pullsDown:NO];
    pop.controlSize = NSControlSizeSmall;
    pop.font = [NSFont systemFontOfSize:11.5];
    pop.target = self;
    pop.action = @selector(ocClockChanged:);
    pop.translatesAutoresizingMaskIntoConstraints = NO;
    return pop;
}

- (void)fillPopup:(NSPopUpButton*)pop values:(const std::vector<int>&)vals selected:(int)selVal {
    [pop removeAllItems];
    NSInteger selectIdx = 0;
    for (size_t i = 0; i < vals.size(); ++i) {
        int v = vals[i];
        NSString* title = (v == 0) ? [self tr:"Сток" en:"Stock"] : [NSString stringWithFormat:@"%d", v];
        [pop addItemWithTitle:title];
        pop.lastItem.tag = v;
        if (v == selVal) selectIdx = static_cast<NSInteger>(i);
    }
    if (selVal > 0 && pop.itemArray[selectIdx].tag != selVal) {
        [pop addItemWithTitle:[NSString stringWithFormat:@"%d", selVal]];
        pop.lastItem.tag = selVal;
        selectIdx = pop.numberOfItems - 1;
    }
    [pop selectItemAtIndex:selectIdx];
}

- (void)buildOcTabView:(NSView*)root {
    self.ocModelPopup = [[NSPopUpButton alloc] initWithFrame:NSZeroRect pullsDown:NO];
    [self.ocModelPopup addItemsWithTitles:@[
        @"Switch v1 (Erista)",
        @"Switch v2 (Mariko)",
        @"Switch Lite",
        @"Switch OLED",
    ]];
    [self.ocModelPopup selectItemAtIndex:static_cast<NSInteger>(_switchModel)];
    self.ocModelPopup.target = self;
    self.ocModelPopup.action = @selector(ocModelChanged:);
    self.ocModelPopup.translatesAutoresizingMaskIntoConstraints = NO;

    self.ocFilePopup = [[NSPopUpButton alloc] initWithFrame:NSZeroRect pullsDown:NO];
    self.ocFilePopup.target = self;
    self.ocFilePopup.action = @selector(ocFileChanged:);
    self.ocFilePopup.translatesAutoresizingMaskIntoConstraints = NO;

    self.ocAddButton = [NSButton buttonWithTitle:@"" target:self action:@selector(ocAddProfile:)];
    self.ocAddButton.translatesAutoresizingMaskIntoConstraints = NO;
    self.ocDeleteButton = [NSButton buttonWithTitle:@"" target:self action:@selector(ocDeleteProfile:)];
    self.ocDeleteButton.translatesAutoresizingMaskIntoConstraints = NO;
    self.ocSaveButton = [NSButton buttonWithTitle:@"" target:self action:@selector(ocSaveConfig:)];
    self.ocSaveButton.translatesAutoresizingMaskIntoConstraints = NO;

    NSScrollView* scroll = [[NSScrollView alloc] initWithFrame:NSZeroRect];
    scroll.hasVerticalScroller = YES;
    scroll.borderType = NSBezelBorder;
    scroll.translatesAutoresizingMaskIntoConstraints = NO;

    self.ocTable = [[NSTableView alloc] initWithFrame:NSZeroRect];
    self.ocTable.dataSource = self;
    self.ocTable.delegate = self;
    self.ocTable.usesAlternatingRowBackgroundColors = YES;
    self.ocTable.rowHeight = 22.0;

    NSTableColumn* cGame = [[NSTableColumn alloc] initWithIdentifier:@"oc_game"];
    cGame.width = 165.0;
    cGame.minWidth = 100.0;
    NSTableColumn* cHh = [[NSTableColumn alloc] initWithIdentifier:@"oc_hh"];
    cHh.width = 95.0;
    NSTableColumn* cDk = [[NSTableColumn alloc] initWithIdentifier:@"oc_dk"];
    cDk.width = 95.0;
    [self.ocTable addTableColumn:cGame];
    [self.ocTable addTableColumn:cHh];
    [self.ocTable addTableColumn:cDk];
    scroll.documentView = self.ocTable;

    NSView* detail = [[NSView alloc] initWithFrame:NSZeroRect];
    detail.translatesAutoresizingMaskIntoConstraints = NO;

    self.ocSelectedTitleLabel = [NSTextField labelWithString:@"—"];
    self.ocSelectedTitleLabel.font = [NSFont boldSystemFontOfSize:13.0];
    self.ocSelectedTitleLabel.lineBreakMode = NSLineBreakByTruncatingTail;
    [self.ocSelectedTitleLabel setContentCompressionResistancePriority:NSLayoutPriorityDefaultLow
                                                        forOrientation:NSLayoutConstraintOrientationHorizontal];
    self.ocSelectedTitleLabel.translatesAutoresizingMaskIntoConstraints = NO;

    self.ocPresetStockBtn = [NSButton buttonWithTitle:@"" target:self action:@selector(ocPresetClicked:)];
    self.ocPresetStockBtn.tag = 0;
    self.ocPresetBatteryBtn = [NSButton buttonWithTitle:@"" target:self action:@selector(ocPresetClicked:)];
    self.ocPresetBatteryBtn.tag = 1;
    self.ocPresetBalancedBtn = [NSButton buttonWithTitle:@"" target:self action:@selector(ocPresetClicked:)];
    self.ocPresetBalancedBtn.tag = 2;
    self.ocPreset60Btn = [NSButton buttonWithTitle:@"" target:self action:@selector(ocPresetClicked:)];
    self.ocPreset60Btn.tag = 3;
    self.ocPresetMaxBtn = [NSButton buttonWithTitle:@"" target:self action:@selector(ocPresetClicked:)];
    self.ocPresetMaxBtn.tag = 4;

    NSStackView* presetsRow = [NSStackView stackViewWithViews:@[
        self.ocPresetStockBtn, self.ocPresetBatteryBtn, self.ocPresetBalancedBtn,
        self.ocPreset60Btn, self.ocPresetMaxBtn
    ]];
    presetsRow.spacing = 4.0;
    presetsRow.translatesAutoresizingMaskIntoConstraints = NO;
    for (NSButton* b in presetsRow.arrangedSubviews) {
        b.controlSize = NSControlSizeSmall;
        b.font = [NSFont systemFontOfSize:11.0];
    }

    self.ocHandheldLbl = [NSTextField labelWithString:@""];
    self.ocChargingLbl = [NSTextField labelWithString:@""];
    self.ocOfficialLbl = [NSTextField labelWithString:@""];
    self.ocDockedLbl = [NSTextField labelWithString:@""];
    for (NSTextField* l in @[self.ocHandheldLbl, self.ocChargingLbl, self.ocOfficialLbl, self.ocDockedLbl]) {
        l.font = [NSFont systemFontOfSize:11.5];
        l.translatesAutoresizingMaskIntoConstraints = NO;
    }

    self.ocHhCpu = [self makeClockPopup]; self.ocHhGpu = [self makeClockPopup]; self.ocHhMem = [self makeClockPopup];
    self.ocChCpu = [self makeClockPopup]; self.ocChGpu = [self makeClockPopup]; self.ocChMem = [self makeClockPopup];
    self.ocOfCpu = [self makeClockPopup]; self.ocOfGpu = [self makeClockPopup]; self.ocOfMem = [self makeClockPopup];
    self.ocDkCpu = [self makeClockPopup]; self.ocDkGpu = [self makeClockPopup]; self.ocDkMem = [self makeClockPopup];

    NSStackView* rowHh = [NSStackView stackViewWithViews:@[self.ocHhCpu, self.ocHhGpu, self.ocHhMem]];
    NSStackView* rowCh = [NSStackView stackViewWithViews:@[self.ocChCpu, self.ocChGpu, self.ocChMem]];
    NSStackView* rowOf = [NSStackView stackViewWithViews:@[self.ocOfCpu, self.ocOfGpu, self.ocOfMem]];
    NSStackView* rowDk = [NSStackView stackViewWithViews:@[self.ocDkCpu, self.ocDkGpu, self.ocDkMem]];
    for (NSStackView* r in @[rowHh, rowCh, rowOf, rowDk]) {
        r.spacing = 6.0;
        r.distribution = NSStackViewDistributionFillEqually;
        r.translatesAutoresizingMaskIntoConstraints = NO;
    }

    self.ocWarningLabel = [NSTextField wrappingLabelWithString:@""];
    self.ocWarningLabel.font = [NSFont systemFontOfSize:11.5];
    self.ocWarningLabel.textColor = [NSColor systemOrangeColor];
    self.ocWarningLabel.translatesAutoresizingMaskIntoConstraints = NO;

    [detail addSubview:self.ocSelectedTitleLabel];
    [detail addSubview:presetsRow];
    [detail addSubview:self.ocHandheldLbl];
    [detail addSubview:rowHh];
    [detail addSubview:self.ocChargingLbl];
    [detail addSubview:rowCh];
    [detail addSubview:self.ocOfficialLbl];
    [detail addSubview:rowOf];
    [detail addSubview:self.ocDockedLbl];
    [detail addSubview:rowDk];
    [detail addSubview:self.ocWarningLabel];

    [root addSubview:self.ocModelPopup];
    [root addSubview:self.ocFilePopup];
    [root addSubview:self.ocAddButton];
    [root addSubview:self.ocDeleteButton];
    [root addSubview:self.ocSaveButton];
    [root addSubview:scroll];
    [root addSubview:detail];

    [NSLayoutConstraint activateConstraints:@[
        [self.ocModelPopup.topAnchor constraintEqualToAnchor:root.topAnchor constant:12.0],
        [self.ocModelPopup.leadingAnchor constraintEqualToAnchor:root.leadingAnchor constant:14.0],

        [self.ocFilePopup.centerYAnchor constraintEqualToAnchor:self.ocModelPopup.centerYAnchor],
        [self.ocFilePopup.leadingAnchor constraintEqualToAnchor:self.ocModelPopup.trailingAnchor constant:8.0],
        [self.ocFilePopup.trailingAnchor constraintLessThanOrEqualToAnchor:self.ocAddButton.leadingAnchor constant:-8.0],

        [self.ocSaveButton.centerYAnchor constraintEqualToAnchor:self.ocModelPopup.centerYAnchor],
        [self.ocSaveButton.trailingAnchor constraintEqualToAnchor:root.trailingAnchor constant:-14.0],

        [self.ocDeleteButton.centerYAnchor constraintEqualToAnchor:self.ocModelPopup.centerYAnchor],
        [self.ocDeleteButton.trailingAnchor constraintEqualToAnchor:self.ocSaveButton.leadingAnchor constant:-6.0],

        [self.ocAddButton.centerYAnchor constraintEqualToAnchor:self.ocModelPopup.centerYAnchor],
        [self.ocAddButton.trailingAnchor constraintEqualToAnchor:self.ocDeleteButton.leadingAnchor constant:-6.0],

        [scroll.topAnchor constraintEqualToAnchor:self.ocModelPopup.bottomAnchor constant:10.0],
        [scroll.leadingAnchor constraintEqualToAnchor:root.leadingAnchor constant:14.0],
        [scroll.bottomAnchor constraintEqualToAnchor:root.bottomAnchor constant:-12.0],
        [scroll.widthAnchor constraintEqualToConstant:340.0],

        [detail.topAnchor constraintEqualToAnchor:scroll.topAnchor],
        [detail.leadingAnchor constraintEqualToAnchor:scroll.trailingAnchor constant:14.0],
        [detail.trailingAnchor constraintEqualToAnchor:root.trailingAnchor constant:-14.0],
        [detail.bottomAnchor constraintEqualToAnchor:scroll.bottomAnchor],

        [self.ocSelectedTitleLabel.topAnchor constraintEqualToAnchor:detail.topAnchor],
        [self.ocSelectedTitleLabel.leadingAnchor constraintEqualToAnchor:detail.leadingAnchor],
        [self.ocSelectedTitleLabel.trailingAnchor constraintEqualToAnchor:detail.trailingAnchor],

        [presetsRow.topAnchor constraintEqualToAnchor:self.ocSelectedTitleLabel.bottomAnchor constant:8.0],
        [presetsRow.leadingAnchor constraintEqualToAnchor:detail.leadingAnchor],
        [presetsRow.trailingAnchor constraintLessThanOrEqualToAnchor:detail.trailingAnchor],

        [self.ocHandheldLbl.topAnchor constraintEqualToAnchor:presetsRow.bottomAnchor constant:12.0],
        [self.ocHandheldLbl.leadingAnchor constraintEqualToAnchor:detail.leadingAnchor],
        [rowHh.topAnchor constraintEqualToAnchor:self.ocHandheldLbl.bottomAnchor constant:4.0],
        [rowHh.leadingAnchor constraintEqualToAnchor:detail.leadingAnchor],
        [rowHh.trailingAnchor constraintEqualToAnchor:detail.trailingAnchor],

        [self.ocChargingLbl.topAnchor constraintEqualToAnchor:rowHh.bottomAnchor constant:10.0],
        [self.ocChargingLbl.leadingAnchor constraintEqualToAnchor:detail.leadingAnchor],
        [rowCh.topAnchor constraintEqualToAnchor:self.ocChargingLbl.bottomAnchor constant:4.0],
        [rowCh.leadingAnchor constraintEqualToAnchor:detail.leadingAnchor],
        [rowCh.trailingAnchor constraintEqualToAnchor:detail.trailingAnchor],

        [self.ocOfficialLbl.topAnchor constraintEqualToAnchor:rowCh.bottomAnchor constant:10.0],
        [self.ocOfficialLbl.leadingAnchor constraintEqualToAnchor:detail.leadingAnchor],
        [rowOf.topAnchor constraintEqualToAnchor:self.ocOfficialLbl.bottomAnchor constant:4.0],
        [rowOf.leadingAnchor constraintEqualToAnchor:detail.leadingAnchor],
        [rowOf.trailingAnchor constraintEqualToAnchor:detail.trailingAnchor],

        [self.ocDockedLbl.topAnchor constraintEqualToAnchor:rowOf.bottomAnchor constant:10.0],
        [self.ocDockedLbl.leadingAnchor constraintEqualToAnchor:detail.leadingAnchor],
        [rowDk.topAnchor constraintEqualToAnchor:self.ocDockedLbl.bottomAnchor constant:4.0],
        [rowDk.leadingAnchor constraintEqualToAnchor:detail.leadingAnchor],
        [rowDk.trailingAnchor constraintEqualToAnchor:detail.trailingAnchor],

        [self.ocWarningLabel.topAnchor constraintEqualToAnchor:rowDk.bottomAnchor constant:12.0],
        [self.ocWarningLabel.leadingAnchor constraintEqualToAnchor:detail.leadingAnchor],
        [self.ocWarningLabel.trailingAnchor constraintEqualToAnchor:detail.trailingAnchor],
    ]];
}

- (bool)currentOcExtended {
    if (_selectedOcFileIdx < _ocFiles.size()) {
        return _ocFiles[_selectedOcFileIdx].is_horizon_oc;
    }
    return false;
}

- (void)reloadOcUI {
    if (!self.ocTable) return;

    [self.ocFilePopup removeAllItems];
    if (_ocFiles.empty()) {
        [self.ocFilePopup addItemWithTitle:[self tr:"Конфиг не найден" en:"No config.ini found"]];
        self.ocFilePopup.enabled = NO;
    } else {
        for (const auto& f : _ocFiles) {
            [self.ocFilePopup addItemWithTitle:[NSString stringWithUTF8String:f.id.c_str()]];
        }
        if (_selectedOcFileIdx < _ocFiles.size()) {
            [self.ocFilePopup selectItemAtIndex:static_cast<NSInteger>(_selectedOcFileIdx)];
        }
        self.ocFilePopup.enabled = YES;
    }

    BOOL hasCfg = _sd.valid() && !_ocFiles.empty() && !_busy;
    self.ocAddButton.enabled = hasCfg;
    self.ocSaveButton.enabled = hasCfg;

    [self.ocTable reloadData];
    [self syncOcControlsFromSelectedProfile];
}

- (void)syncOcControlsFromSelectedProfile {
    if (!self.ocTable) return;
    NSInteger row = self.ocTable.selectedRow;
    BOOL valid = (row >= 0 && static_cast<size_t>(row) < _ocConfig.profiles.size());
    self.ocDeleteButton.enabled = valid && !_busy;

    bool ext = [self currentOcExtended];
    bool dockOk = switchkit::model_supports_dock(_switchModel);

    for (NSButton* b in @[self.ocPresetStockBtn, self.ocPresetBatteryBtn, self.ocPresetBalancedBtn,
                          self.ocPreset60Btn, self.ocPresetMaxBtn]) {
        b.enabled = valid && !_busy;
    }
    for (NSPopUpButton* p in @[self.ocHhCpu, self.ocHhGpu, self.ocHhMem,
                               self.ocChCpu, self.ocChGpu, self.ocChMem,
                               self.ocOfCpu, self.ocOfGpu, self.ocOfMem]) {
        p.enabled = valid && !_busy;
    }
    for (NSPopUpButton* p in @[self.ocDkCpu, self.ocDkGpu, self.ocDkMem]) {
        p.enabled = valid && !_busy && dockOk;
    }

    self.ocDockedLbl.stringValue = dockOk
        ? [self tr:"Док (CPU / GPU / RAM):" en:"Docked (CPU / GPU / RAM):"]
        : [self tr:"Док (недоступен на Lite):" en:"Docked (N/A on Lite):"];

    if (!valid) {
        self.ocSelectedTitleLabel.stringValue = _ocFiles.empty()
            ? [self tr:"Подключи SD с sys-clk или horizon-oc" en:"Connect SD with sys-clk or horizon-oc"]
            : [self tr:"Выбери профиль слева" en:"Select a profile on the left"];
        self.ocWarningLabel.stringValue = @"";
        return;
    }

    const switchkit::OcProfile& prof = _ocConfig.profiles[static_cast<size_t>(row)];
    self.ocSelectedTitleLabel.stringValue = [NSString stringWithFormat:@"%s (%s)",
                                             prof.display_name.c_str(), prof.tid.c_str()];

    auto cpus = switchkit::cpu_clocks_for(_switchModel, ext);
    auto gpus = switchkit::gpu_clocks_for(_switchModel, ext);
    auto mems = switchkit::mem_clocks_for(_switchModel, ext);

    [self fillPopup:self.ocHhCpu values:cpus selected:prof.handheld_cpu];
    [self fillPopup:self.ocHhGpu values:gpus selected:prof.handheld_gpu];
    [self fillPopup:self.ocHhMem values:mems selected:prof.handheld_mem];

    [self fillPopup:self.ocChCpu values:cpus selected:prof.handheld_charging_cpu];
    [self fillPopup:self.ocChGpu values:gpus selected:prof.handheld_charging_gpu];
    [self fillPopup:self.ocChMem values:mems selected:prof.handheld_charging_mem];

    [self fillPopup:self.ocOfCpu values:cpus selected:prof.handheld_charging_official_cpu];
    [self fillPopup:self.ocOfGpu values:gpus selected:prof.handheld_charging_official_gpu];
    [self fillPopup:self.ocOfMem values:mems selected:prof.handheld_charging_official_mem];

    [self fillPopup:self.ocDkCpu values:cpus selected:prof.docked_cpu];
    [self fillPopup:self.ocDkGpu values:gpus selected:prof.docked_gpu];
    [self fillPopup:self.ocDkMem values:mems selected:prof.docked_mem];

    std::string warn = switchkit::validate_profile_warning(_switchModel, prof, ext, _lang);
    self.ocWarningLabel.stringValue = warn.empty() ? @"" : [NSString stringWithUTF8String:warn.c_str()];
}

- (void)ocModelChanged:(id)sender {
    (void)sender;
    NSInteger idx = self.ocModelPopup.indexOfSelectedItem;
    if (idx >= 0 && idx <= 3) {
        _switchModel = static_cast<switchkit::SwitchModel>(idx);
        [[NSUserDefaults standardUserDefaults] setInteger:idx forKey:@"switchModel"];
        [self syncOcControlsFromSelectedProfile];
    }
}

- (void)ocFileChanged:(id)sender {
    (void)sender;
    NSInteger idx = self.ocFilePopup.indexOfSelectedItem;
    if (idx < 0 || static_cast<size_t>(idx) >= _ocFiles.size()) return;
    _selectedOcFileIdx = static_cast<size_t>(idx);
    std::string path = _ocFiles[_selectedOcFileIdx].path;
    dispatch_async(_workerQueue, ^{
        std::string err;
        switchkit::OcConfig cfg = switchkit::load_oc_config(path, self->_titleDb, err);
        dispatch_async(dispatch_get_main_queue(), ^{
            self->_ocConfig = std::move(cfg);
            [self reloadOcUI];
        });
    });
}

- (void)ocClockChanged:(id)sender {
    (void)sender;
    NSInteger row = self.ocTable.selectedRow;
    if (row < 0 || static_cast<size_t>(row) >= _ocConfig.profiles.size()) return;
    switchkit::OcProfile& p = _ocConfig.profiles[static_cast<size_t>(row)];

    p.handheld_cpu = static_cast<int>(self.ocHhCpu.selectedItem.tag);
    p.handheld_gpu = static_cast<int>(self.ocHhGpu.selectedItem.tag);
    p.handheld_mem = static_cast<int>(self.ocHhMem.selectedItem.tag);

    p.handheld_charging_cpu = static_cast<int>(self.ocChCpu.selectedItem.tag);
    p.handheld_charging_gpu = static_cast<int>(self.ocChGpu.selectedItem.tag);
    p.handheld_charging_mem = static_cast<int>(self.ocChMem.selectedItem.tag);

    p.handheld_charging_official_cpu = static_cast<int>(self.ocOfCpu.selectedItem.tag);
    p.handheld_charging_official_gpu = static_cast<int>(self.ocOfGpu.selectedItem.tag);
    p.handheld_charging_official_mem = static_cast<int>(self.ocOfMem.selectedItem.tag);

    if (switchkit::model_supports_dock(_switchModel)) {
        p.docked_cpu = static_cast<int>(self.ocDkCpu.selectedItem.tag);
        p.docked_gpu = static_cast<int>(self.ocDkGpu.selectedItem.tag);
        p.docked_mem = static_cast<int>(self.ocDkMem.selectedItem.tag);
    }

    [self.ocTable reloadDataForRowIndexes:[NSIndexSet indexSetWithIndex:static_cast<NSUInteger>(row)]
                            columnIndexes:[NSIndexSet indexSetWithIndexesInRange:NSMakeRange(0, 3)]];
    std::string warn = switchkit::validate_profile_warning(_switchModel, p, [self currentOcExtended], _lang);
    self.ocWarningLabel.stringValue = warn.empty() ? @"" : [NSString stringWithUTF8String:warn.c_str()];
}

- (void)ocPresetClicked:(NSButton*)sender {
    NSInteger row = self.ocTable.selectedRow;
    if (row < 0 || static_cast<size_t>(row) >= _ocConfig.profiles.size()) return;
    switchkit::OcPreset preset = static_cast<switchkit::OcPreset>(sender.tag);
    switchkit::OcProfile p = switchkit::make_preset(_switchModel, preset, [self currentOcExtended]);
    p.tid = _ocConfig.profiles[static_cast<size_t>(row)].tid;
    p.display_name = _ocConfig.profiles[static_cast<size_t>(row)].display_name;
    _ocConfig.profiles[static_cast<size_t>(row)] = std::move(p);
    [self.ocTable reloadDataForRowIndexes:[NSIndexSet indexSetWithIndex:static_cast<NSUInteger>(row)]
                            columnIndexes:[NSIndexSet indexSetWithIndexesInRange:NSMakeRange(0, 3)]];
    [self syncOcControlsFromSelectedProfile];
}

- (void)ocAddProfile:(id)sender {
    (void)sender;
    NSAlert* alert = [[NSAlert alloc] init];
    alert.messageText = [self tr:"Новый OC-профиль" en:"New OC Profile"];
    alert.informativeText = [self tr:"Введи 16-значный Title ID (например 01009AA000FAA000):"
                                  en:"Enter 16-hex Title ID (e.g. 01009AA000FAA000):"];
    [alert addButtonWithTitle:[self tr:"Добавить" en:"Add"]];
    [alert addButtonWithTitle:[self tr:"Отмена" en:"Cancel"]];

    NSTextField* input = [[NSTextField alloc] initWithFrame:NSMakeRect(0, 0, 260, 24)];
    input.placeholderString = @"01009AA000FAA000";
    alert.accessoryView = input;

    if ([alert runModal] != NSAlertFirstButtonReturn) return;
    std::string tid = switchkit::upper_hex(input.stringValue.UTF8String);
    if (!switchkit::is_valid_tid(tid)) {
        self.ocWarningLabel.stringValue = [self tr:"Неверный Title ID (нужно 16 hex-символов)"
                                                en:"Invalid Title ID (16 hex characters required)"];
        return;
    }

    switchkit::OcProfile p = switchkit::make_preset(_switchModel, switchkit::OcPreset::Balanced, [self currentOcExtended]);
    p.tid = tid;
    std::string looked = _titleDb.lookup(tid);
    p.display_name = looked.empty() ? tid : looked;
    _ocConfig.profiles.push_back(std::move(p));
    [self.ocTable reloadData];
    NSInteger last = static_cast<NSInteger>(_ocConfig.profiles.size()) - 1;
    if (last >= 0) {
        [self.ocTable selectRowIndexes:[NSIndexSet indexSetWithIndex:static_cast<NSUInteger>(last)]
                  byExtendingSelection:NO];
    }
    [self syncOcControlsFromSelectedProfile];
}

- (void)ocDeleteProfile:(id)sender {
    (void)sender;
    NSInteger row = self.ocTable.selectedRow;
    if (row < 0 || static_cast<size_t>(row) >= _ocConfig.profiles.size()) return;
    _ocConfig.profiles.erase(_ocConfig.profiles.begin() + row);
    [self.ocTable reloadData];
    [self syncOcControlsFromSelectedProfile];
}

- (void)ocSaveConfig:(id)sender {
    (void)sender;
    if (_selectedOcFileIdx >= _ocFiles.size() || _busy) return;
    std::string path = _ocFiles[_selectedOcFileIdx].path;
    switchkit::OcConfig cfgCopy = _ocConfig;
    _busy = YES;
    [self reloadOcUI];

    dispatch_async(_workerQueue, ^{
        std::string err;
        bool ok = switchkit::save_oc_config(path, cfgCopy, err);
        dispatch_async(dispatch_get_main_queue(), ^{
            self->_busy = NO;
            self.ocWarningLabel.stringValue = ok
                ? [self tr:"Конфиг сохранён на SD без ._* мусора." en:"Config saved to SD without ._* junk."]
                : [NSString stringWithUTF8String:err.c_str()];
            [self reloadOcUI];
        });
    });
}

- (NSInteger)numberOfRowsInTableView:(NSTableView*)tableView {
    if (tableView == self.ocTable) {
        return static_cast<NSInteger>(_ocConfig.profiles.size());
    }
    if (tableView == self.saveTable) {
        return static_cast<NSInteger>([self activeSaveList].size());
    }
    if (tableView == self.albumTable) {
        return static_cast<NSInteger>(_albumItems.size());
    }
    return static_cast<NSInteger>(_mods.size());
}

- (NSView*)tableView:(NSTableView*)tableView viewForTableColumn:(NSTableColumn*)tableColumn row:(NSInteger)row {
    if (tableView == self.albumTable) {
        if (row < 0 || static_cast<size_t>(row) >= _albumItems.size()) return nil;
        const switchkit::AlbumItem& a = _albumItems[static_cast<size_t>(row)];
        NSTextField* tf = [tableView makeViewWithIdentifier:@"altxt" owner:self];
        if (!tf) {
            tf = [NSTextField labelWithString:@""];
            tf.identifier = @"altxt";
            tf.lineBreakMode = NSLineBreakByTruncatingTail;
            tf.font = [NSFont systemFontOfSize:11.5];
        }
        NSString* cid = tableColumn.identifier;
        if ([cid isEqualToString:@"al_date"]) {
            tf.stringValue = [NSString stringWithUTF8String:a.date_str.c_str()];
        } else if ([cid isEqualToString:@"al_game"]) {
            tf.stringValue = [NSString stringWithUTF8String:a.game_label.c_str()];
        } else if ([cid isEqualToString:@"al_type"]) {
            tf.stringValue = a.is_video ? @"MP4" : @"JPG";
        } else if ([cid isEqualToString:@"al_size"]) {
            tf.stringValue = format_size(a.size_bytes, _lang);
        }
        return tf;
    }

    if (tableView == self.saveTable) {
        const auto& list = [self activeSaveList];
        if (row < 0 || static_cast<size_t>(row) >= list.size()) return nil;
        const switchkit::SaveEntry& s = list[static_cast<size_t>(row)];
        NSTextField* tf = [tableView makeViewWithIdentifier:@"svtxt" owner:self];
        if (!tf) {
            tf = [NSTextField labelWithString:@""];
            tf.identifier = @"svtxt";
            tf.lineBreakMode = NSLineBreakByTruncatingTail;
            tf.font = [NSFont systemFontOfSize:11.5];
        }
        NSString* cid = tableColumn.identifier;
        if ([cid isEqualToString:@"sv_game"]) {
            tf.stringValue = [NSString stringWithUTF8String:s.game_name.c_str()];
        } else if ([cid isEqualToString:@"sv_bak"]) {
            tf.stringValue = [NSString stringWithUTF8String:s.backup_name.c_str()];
        } else if ([cid isEqualToString:@"sv_size"]) {
            tf.stringValue = format_size(s.size_bytes, _lang);
        } else if ([cid isEqualToString:@"sv_date"]) {
            tf.stringValue = [NSString stringWithUTF8String:s.modified_str.c_str()];
        }
        return tf;
    }

    if (tableView == self.ocTable) {
        if (row < 0 || static_cast<size_t>(row) >= _ocConfig.profiles.size()) return nil;
        const switchkit::OcProfile& p = _ocConfig.profiles[static_cast<size_t>(row)];
        NSTextField* tf = [tableView makeViewWithIdentifier:@"octxt" owner:self];
        if (!tf) {
            tf = [NSTextField labelWithString:@""];
            tf.identifier = @"octxt";
            tf.lineBreakMode = NSLineBreakByTruncatingTail;
            tf.font = [NSFont systemFontOfSize:11.5];
        }
        NSString* cid = tableColumn.identifier;
        if ([cid isEqualToString:@"oc_game"]) {
            tf.stringValue = [NSString stringWithUTF8String:p.display_name.c_str()];
        } else if ([cid isEqualToString:@"oc_hh"]) {
            tf.stringValue = (p.handheld_cpu || p.handheld_gpu)
                ? [NSString stringWithFormat:@"%d/%d", p.handheld_cpu, p.handheld_gpu]
                : @"—";
        } else if ([cid isEqualToString:@"oc_dk"]) {
            tf.stringValue = (p.docked_cpu || p.docked_gpu)
                ? [NSString stringWithFormat:@"%d/%d", p.docked_cpu, p.docked_gpu]
                : @"—";
        }
        return tf;
    }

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
    NSTableView* tv = notification.object;
    if (tv == self.ocTable) {
        [self syncOcControlsFromSelectedProfile];
        return;
    }
    if (tv == self.saveTable) {
        NSInteger srow = self.saveTable.selectedRow;
        BOOL onVault = (self.saveSourceSeg.selectedSegment == 1);
        const auto& list = [self activeSaveList];
        self.saveRestoreBtn.enabled = (onVault && _sd.valid() && !_busy && srow >= 0 && static_cast<size_t>(srow) < list.size());
        return;
    }
    if (tv == self.albumTable) {
        [self updateAlbumPreview];
        return;
    }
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
