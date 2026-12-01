//
//  module.swift
//  Kit
//
//  Created by Serhiy Mytrovtsiy on 09/04/2020.
//  Copyright © 2020 Serhiy Mytrovtsiy. All rights reserved.
//

import Cocoa

private final class ModuleIconStorage {
    private let lock = NSLock()
    private let symbol: String?
    private let alternativeSymbol: String?
    private var loaded: Bool = false
    private var cached: NSImage?
    
    init(symbol: String?, alternativeSymbol: String?) {
        self.symbol = symbol
        self.alternativeSymbol = alternativeSymbol
    }
    
    var image: NSImage? {
        self.lock.lock()
        defer { self.lock.unlock() }
        if self.loaded { return self.cached }
        self.loaded = true
        if let symbol = self.symbol {
            self.cached = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        }
        if self.cached == nil, let alt = self.alternativeSymbol {
            self.cached = NSImage(systemSymbolName: alt, accessibilityDescription: nil)
        }
        return self.cached
    }
    
    func set(_ image: NSImage?) {
        self.lock.lock()
        self.loaded = true
        self.cached = image
        self.lock.unlock()
    }
}

public struct module_c {
    public var name: String
    private let iconStorage: ModuleIconStorage
    public var icon: NSImage? {
        get { self.iconStorage.image }
        set { self.iconStorage.set(newValue) }
    }
    
    public var defaultState: Bool = false
    internal var defaultWidget: widget_t = .unknown
    internal var availableWidgets: [widget_t] = []
    
    internal var widgetsConfig: NSDictionary = NSDictionary()
    internal var settingsConfig: NSDictionary = NSDictionary()
    internal var previewConfig: NSDictionary = NSDictionary()
    internal var summaryConfig: NSDictionary = NSDictionary()
    
    // read for every module on every reading; the config never changes after init
    public private(set) var hasPreview: Bool = false
    public private(set) var hasSummary: Bool = false
    
    init(in path: String) {
        let dict: NSDictionary = NSDictionary(contentsOfFile: path)!
        
        if let name = dict["Name"] as? String {
            self.name = name
        } else {
            fatalError("failed to initialize module, name is missing")
        }
        
        if let state = dict["State"] as? Bool {
            self.defaultState = state
        }
        self.iconStorage = ModuleIconStorage(
            symbol: dict["Symbol"] as? String,
            alternativeSymbol: dict["AlternativeSymbol"] as? String
        )
        
        if let widgetsDict = dict["Widgets"] as? NSDictionary {
            var list: [String: Int] = [:]
            self.widgetsConfig = widgetsDict
            
            for widgetName in widgetsDict.allKeys {
                if let widget = widget_t(rawValue: widgetName as! String) {
                    let widgetDict = widgetsDict[widgetName as! String] as! NSDictionary
                    if widgetDict["Default"] as! Bool {
                        self.defaultWidget = widget
                    }
                    var order = 0
                    if let o = widgetDict["Order"] as? Int {
                        order = o
                    }
                    
                    list[widgetName as! String] = order
                }
            }
            
            self.availableWidgets = list.sorted(by: { $0.1 < $1.1 }).map{ (widget_t(rawValue: $0.key) ?? .unknown) }
        }
        
        if let settingsDict = dict["Settings"] as? NSDictionary {
            self.settingsConfig = settingsDict
        }
        
        if let previewDict = dict["Preview"] as? NSDictionary {
            self.previewConfig = previewDict
        }
        
        if let summaryDict = dict["Summary"] as? NSDictionary {
            self.summaryConfig = summaryDict
        }
        
        self.hasPreview = self.previewConfig["available"] as? Bool ?? false
        self.hasSummary = self.summaryConfig["menu_bar"] as? Bool ?? false
    }
}

open class Module {
    public var config: module_c
    
    public var available: Bool = false
    public var enabled: Bool = false
    
    public var menuBar: MenuBar
    public var window: Window? = nil
    
    private var _portal: Portal_p? = nil
    private var portalResolved: Bool = false
    open var supportsPortal: Bool { false }
    public var hasPortal: Bool { self._portal != nil || self.supportsPortal }
    public var portal: Portal_p? {
        if let p = self._portal { return p }
        guard !self.portalResolved, self.supportsPortal else { return nil }
        self.portalResolved = true
        self._portal = self.makePortal()
        return self._portal
    }
    
    public var name: String { self.config.name }
    public var combinedPosition: Int {
        get { Store.shared.int(key: "\(self.name)_position", defaultValue: 0) }
        set { Store.shared.set(key: "\(self.name)_position", value: newValue) }
    }
    public var userDefaults: UserDefaults? = UserDefaults(suiteName: "\(Bundle.main.object(forInfoDictionaryKey: "TeamId") as! String).eu.exelban.Stats.widgets")
    
    private var cachedKeyboardShortcut: [UInt16] = []
    public var popupKeyboardShortcut: [UInt16] {
        self.popupView?.keyboardShortcut ?? self.cachedKeyboardShortcut
    }
    
    public let moduleType: ModuleType
    
    private var settingsView: Settings_v? = nil
    private var settingsResolved: Bool = false
    private var popup: PopupWindow? = nil
    private var popupView: Popup_p? = nil
    private var popupResolved: Bool = false
    private var notificationsView: NotificationsWrapper? = nil
    private var notificationsResolved: Bool = false
    private var previewView: PreviewWrapper? = nil
    private var previewResolved: Bool = false
    
    private let log: NextLog
    private var readers: [Reader_p] = []
    private var readersInitialized: Bool = false
    private var popupVisible = false
    private var popupReleaseWork: DispatchWorkItem?
    public var isPopupVisible: Bool { self.popupVisible }
    private var settingsVisible = false
    public var isSettingsVisible: Bool { self.settingsVisible }
    
    public var summaryCallback: ((ModuleType, Double?) -> Void)? = nil
    
    private var pauseState: Bool {
        get { Store.shared.bool(key: "pause", defaultValue: false) }
        set { Store.shared.set(key: "pause", value: newValue) }
    }
    
    public init(
        moduleType: ModuleType,
        popup: Popup_p? = nil,
        settings: Settings_v? = nil,
        portal: Portal_p? = nil,
        notifications: NotificationsWrapper? = nil,
        preview: PreviewWrapper? = nil
    ) {
        self.moduleType = moduleType
        self._portal = portal
        self.portalResolved = portal != nil
        self.config = module_c(in: Bundle(for: type(of: self)).path(forResource: "config", ofType: "plist")!)
        
        self.log = NextLog.shared.copy(category: self.config.name)
        self.settingsView = settings
        self.settingsResolved = settings != nil
        self.popupView = popup
        self.popupResolved = popup != nil
        self.notificationsView = notifications
        self.notificationsResolved = notifications != nil
        self.previewView = preview
        self.previewResolved = preview != nil
        self.menuBar = MenuBar(moduleName: self.config.name)
        self.cachedKeyboardShortcut = Store.shared.array(key: "\(self.config.name)_popup_keyboardShortcut", defaultValue: []) as? [UInt16] ?? []
        self.commonInit()
    }
    
    open func makePopup() -> Popup_p? { nil }
    open func makeSettings() -> Settings_v? { nil }
    open func makePortal() -> Portal_p? { nil }
    open func makeNotifications() -> NotificationsWrapper? { nil }
    open func makePreview() -> PreviewWrapper? { nil }
    
    private func commonInit() {
        self.available = self.isAvailable()
        self.enabled = Store.shared.bool(key: "\(self.config.name)_state", defaultValue: self.config.defaultState)
        self.userDefaults?.set(self.enabled, forKey: "\(self.config.name)_state")
        
        if !self.available {
            debug("Module is not available", log: self.log)
            
            if self.enabled {
                self.enabled = false
                Store.shared.set(key: "\(self.config.name)_state", value: false)
            }
            
            return
        } else if self.pauseState {
            self.disable()
        }
        
        NotificationCenter.default.addObserver(self, selector: #selector(self.listenForMouseDownInSettings), name: .clickInSettings, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(self.listenForModuleToggle), name: .toggleModule, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(self.listenForPopupToggle), name: .togglePopup, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(self.listenForToggleWidget), name: .toggleWidget, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(self.listenForWindowOpen), name: .openWindow, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(self.listenForKeyboardShortcutChange), name: .popupKeyboardShortcutChanged, object: nil)
        
        // swiftlint:disable empty_count
        if self.config.widgetsConfig.count != 0 {
            // swiftlint:enable empty_count
            self.initWidgets()
        } else {
            debug("Module started without widget", log: self.log)
        }
    }
    
    deinit {
        NotificationCenter.default.removeObserver(self)
    }
    
    private func resolveSettingsView() -> Settings_v? {
        if !self.settingsResolved {
            self.settingsResolved = true
            self.settingsView = self.makeSettings()
        }
        return self.settingsView
    }
    
    private func resolvePopupView() -> Popup_p? {
        if !self.popupResolved {
            self.popupResolved = true
            self.popupView = self.makePopup()
        }
        return self.popupView
    }
    
    private func resolveNotificationsView() -> NotificationsWrapper? {
        if !self.notificationsResolved {
            self.notificationsResolved = true
            self.notificationsView = self.makeNotifications()
        }
        return self.notificationsView
    }
    
    private func resolvePreviewView() -> PreviewWrapper? {
        if !self.previewResolved {
            self.previewResolved = true
            self.previewView = self.makePreview()
        }
        return self.previewView
    }
    
    // create the settings window when first opened
    public func ensureSettingsWindow() -> Window? {
        guard self.available else { return nil }
        if let window = self.window { return window }
        
        self.window = Window(
            config: self.config,
            widgets: self.menuBar.widgets,
            modulePreview: self.resolvePreviewView(),
            moduleSettings: self.resolveSettingsView(),
            popupProvider: { [weak self] in self?.resolvePopupView() },
            notificationsProvider: { [weak self] in self?.resolveNotificationsView() }
        )
        self.window?.setState(self.enabled)
        
        return self.window
    }
    
    public func releaseSettingsWindow() {
        self.window?.detachViews()
        self.window = nil
    }
    
    // override in subclasses to defer reader allocation until the module is mounted or enabled
    open func setupReaders() {}
    
    private func ensureReaders() {
        guard self.available, !self.readersInitialized else { return }
        self.readersInitialized = true
        self.setupReaders()
    }
    
    // load function which call when app start
    public func mount() {
        guard self.enabled else { return }
        self.ensureReaders()
        self.menuBar.enable()
        self.startReaders()
    }
    
    // disable module
    public func unmount() {
        self.enabled = false
        self.available = false
    }
    
    // terminate function which call before app termination
    public func terminate() {
        self.willTerminate()
        self.readers.forEach{
            $0.stop()
            $0.terminate()
        }
        self.menuBar.disable()
        debug("Module terminated", log: self.log)
    }
    
    // function to call before module terminate
    open func willTerminate() {}
    
    // set module state to enabled
    public func enable() {
        guard self.available else { return }
        
        self.enabled = true
        Store.shared.set(key: "\(self.config.name)_state", value: true)
        self.userDefaults?.set(true, forKey: "\(self.config.name)_state")
        self.ensureReaders()
        self.menuBar.enable()
        self.startReaders()
        self.window?.setState(self.enabled)
        debug("Module enabled", log: self.log)
    }
    
    // set module state to disabled
    public func disable() {
        guard self.available else { return }
        
        self.enabled = false
        self.summaryCallback(nil)
        if !self.pauseState { // omit saving the disable state when toggle by pause, need for resume state restoration
            Store.shared.set(key: "\(self.config.name)_state", value: false)
            self.userDefaults?.set(false, forKey: "\(self.config.name)_state")
        }
        self.readers.forEach {
            $0.lock()
            $0.stop()
        }
        self.popupVisible = false
        self.menuBar.disable()
        self.window?.setState(self.enabled)
        self.popup?.setIsVisible(false)
        debug("Module disabled", log: self.log)
    }
    
    public func setReaders(_ list: [Reader_p?]) {
        self.readers = list.filter({ $0 != nil }).map({ $0! as Reader_p })
    }
    
    public func summaryCallback(_ value: Double?) {
        guard self.config.hasSummary, let callback = self.summaryCallback else { return }
        
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            callback(self.moduleType, value)
        }
    }
    
    // determine if module is available (can be overrided in module)
    open func isAvailable() -> Bool { return true }
    
    // load the widget and set up. Calls when module init
    private func initWidgets() {
        guard self.available else { return }
        
        self.config.availableWidgets.forEach { (widgetType: widget_t) in
            if let widget = widgetType.new(
                module: self.config.name,
                config: self.config.widgetsConfig,
                defaultWidget: self.config.defaultWidget,
                icon: self.config.icon
            ) {
                self.menuBar.append(widget)
            }
        }
    }
    
    // call when popup appear/disappear
    private func popupVisibilityCallback(_ state: Bool) {
        self.popupVisible = state
        self.updateReaderVisibility()
        
        // A hidden panel keeps its window backing store and layer tree (a few MB per popup) for the rest of the
        // session; drop it once it has stayed closed for a while. It is rebuilt on the next open.
        self.popupReleaseWork?.cancel()
        self.popupReleaseWork = nil
        guard !state else { return }
        let work = DispatchWorkItem { [weak self] in
            guard let self, let popup = self.popup, !popup.isVisible else { return }
            popup.close()
            self.popup = nil
            // popup content is freed on close, but malloc keeps the emptied pages; hand them back to the system
            DispatchQueue.global(qos: .utility).async {
                _ = malloc_zone_pressure_relief(nil, 0)
            }
        }
        self.popupReleaseWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 30, execute: work)
    }
    
    @objc private func listenForWindowOpen(_ notification: Notification) {
        guard let state = notification.userInfo?["state"] as? Bool else { return }
        self.settingsVisible = state && (notification.userInfo?["module"] as? String == self.config.name)
        self.updateReaderVisibility()
    }
    
    private func readerHasVisibleConsumer(_ reader: Reader_p) -> Bool {
        // Regular readers can enter sleep mode while either view is already open.
        let shared = reader.sleep || (!reader.popup && !reader.preview)
        return self.enabled && (
            (self.popupVisible && (reader.popup || shared)) ||
            (self.settingsVisible && (reader.preview || shared))
        )
    }
    
    private func startReaders() {
        self.readers.forEach { reader in
            reader.initStoreValues(title: self.config.name)
            if self.readerHasVisibleConsumer(reader) {
                reader.unlock()
            } else {
                reader.lock()
            }
            reader.start()
        }
    }
    
    private func updateReaderVisibility() {
        self.readers.forEach { reader in
            let visible = self.readerHasVisibleConsumer(reader)
            if visible {
                reader.unlock()
            } else {
                reader.lock()
            }
            guard reader.popup || reader.preview || reader.sleep else { return }
            
            if visible {
                reader.initStoreValues(title: self.config.name)
                reader.start()
            } else {
                reader.pause()
            }
        }
    }
    
    @objc private func listenForPopupToggle(_ notification: Notification) {
        guard let name = notification.userInfo?["module"] as? String,
              let buttonOrigin = notification.userInfo?["origin"] as? CGPoint,
              let buttonCenter = notification.userInfo?["center"] as? CGFloat,
              self.config.name == name else {
            return
        }
        
        let popupView = self.resolvePopupView()
        if self.popup?.isVisible != true, let view = popupView as? PopupWrapper {
            view.prepareForDisplay()
        }
        if self.popup == nil {
            self.popup = PopupWindow(title: self.config.name, module: self.moduleType, view: popupView, visibilityCallback: self.popupVisibilityCallback)
        }
        guard let popup = self.popup else { return }
        
        var reopen: Bool = false
        if let widget = notification.userInfo?["widget"] as? widget_t {
            reopen = popup.openedBy != nil && popup.openedBy != widget
            popup.openedBy = widget
        }
        
        if !popup.occlusionState.contains(.visible) || reopen {
            popup.contentView?.invalidateIntrinsicContentSize()
            
            let windowCenter = popup.contentView!.intrinsicContentSize.width / 2
            var x = buttonOrigin.x - windowCenter + buttonCenter
            let y = buttonOrigin.y - popup.contentView!.intrinsicContentSize.height - 3
            
            let buttonPoint = NSPoint(x: buttonOrigin.x + buttonCenter, y: buttonOrigin.y)
            if let screen = NSScreen.screens.first(where: { $0.frame.contains(buttonPoint) }) ?? NSScreen.main {
                if x + popup.contentView!.intrinsicContentSize.width > screen.frame.maxX {
                    x = screen.frame.maxX - popup.contentView!.intrinsicContentSize.width - 3
                }
                if x < screen.frame.minX {
                    x = screen.frame.minX + 3
                }
            }
            
            popup.show(at: NSPoint(x: x, y: y))
        } else {
            popup.locked = false
            popup.openedBy = nil
            popup.setIsVisible(false)
        }
    }
    
    @objc private func listenForModuleToggle(_ notification: Notification) {
        if let name = notification.userInfo?["module"] as? String {
            if name == self.config.name {
                if let state = notification.userInfo?["state"] as? Bool {
                    if state && !self.enabled {
                        self.enable()
                    } else if !state && self.enabled {
                        self.disable()
                    }
                } else {
                    if self.enabled {
                        self.disable()
                    } else {
                        self.enable()
                    }
                }
            }
            
            if self.pauseState == true {
                self.pauseState = false
                NotificationCenter.default.post(name: .pause, object: nil, userInfo: ["state": false])
            }
        }
    }
    
    @objc private func listenForMouseDownInSettings() {
        if let popup = self.popup, popup.isVisible && !popup.locked {
            self.popup?.setIsVisible(false)
        }
    }
    
    @objc private func listenForKeyboardShortcutChange(_ notification: Notification) {
        guard let name = notification.userInfo?["module"] as? String, name == self.config.name else {
            return
        }
        self.cachedKeyboardShortcut = Store.shared.array(key: "\(self.config.name)_popup_keyboardShortcut", defaultValue: []) as? [UInt16] ?? []
    }
    
    @objc private func listenForToggleWidget(_ notification: Notification) {
        guard let name = notification.userInfo?["module"] as? String, name == self.config.name else {
            return
        }
        if !self.enabled && self.menuBar.widgets.contains(where: { $0.isActive }) {
            NotificationCenter.default.post(name: .toggleModule, object: nil, userInfo: ["module": self.config.name, "state": true])
        }
    }
}
