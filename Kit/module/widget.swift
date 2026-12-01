//
//  widget.swift
//  Kit
//
//  Created by Serhiy Mytrovtsiy on 10/04/2020.
//  Using Swift 5.0.
//  Running on macOS 10.15.
//
//  Copyright © 2020 Serhiy Mytrovtsiy. All rights reserved.
//

import Cocoa

public enum widget_t: String {
    case unknown = ""
    case mini = "mini"
    case lineChart = "line_chart"
    case barChart = "bar_chart"
    case pieChart = "pie_chart"
    case networkChart = "network_chart"
    case speed = "speed"
    case battery = "battery"
    case batteryDetails = "battery_details"
    case stack = "sensors" // to replace
    case memory = "memory"
    case label = "label"
    case tachometer = "tachometer"
    case state = "state"
    case text = "text"
    case icon = "icon"
    
    public func new(module: String, config: NSDictionary, defaultWidget: widget_t, icon: @autoclosure @escaping () -> NSImage? = nil) -> SWidget? {
        guard self != .unknown, let widgetConfig: NSDictionary = config[self.rawValue] as? NSDictionary else { return nil }
        
        return SWidget(
            self,
            defaultWidget: defaultWidget,
            module: module,
            itemProvider: { self.newView(module: module, config: widgetConfig, icon: icon(), preview: false)! },
            image: self.previewImage(module: module, config: widgetConfig, icon: icon())
        )
    }
    
    private func newView(module: String, config widgetConfig: NSDictionary, icon: NSImage?, preview: Bool) -> widget_p? {
        switch self {
        case .mini:
            return Mini(title: module, config: widgetConfig, preview: preview)
        case .lineChart:
            return LineChart(title: module, config: widgetConfig, preview: preview)
        case .barChart:
            return BarChart(title: module, config: widgetConfig, preview: preview)
        case .pieChart:
            return PieChart(title: module, config: widgetConfig, preview: preview)
        case .networkChart:
            return NetworkChart(title: module, config: widgetConfig, preview: preview)
        case .speed:
            return SpeedWidget(title: module, config: widgetConfig, preview: preview)
        case .battery:
            return BatteryWidget(title: module, preview: preview)
        case .batteryDetails:
            return BatteryDetailsWidget(title: module, preview: preview)
        case .stack:
            return StackWidget(title: module, config: widgetConfig, preview: preview)
        case .memory:
            return MemoryWidget(title: module, config: widgetConfig, preview: preview)
        case .label:
            return Label(title: module, config: widgetConfig)
        case .tachometer:
            return Tachometer(title: module, preview: preview)
        case .state:
            return DotWidget(title: module, config: widgetConfig, preview: preview)
        case .text:
            return TextWidget(title: module, preview: preview)
        case .icon:
            return IconWidget(title: module, config: widgetConfig, icon: icon, preview: preview)
        default: return nil
        }
    }
    
    private func previewImage(module: String, config: NSDictionary, icon: NSImage?) -> NSImage {
        if self == .icon, let image = icon?.withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 14, weight: .regular)) ?? icon {
            return image
        }
        
        if let view = self.newView(module: module, config: config, icon: icon, preview: true) {
            var width: CGFloat = view.bounds.width
            
            switch view {
            case is Mini:
                if module == "Battery" {
                    width = view.bounds.width + 3
                }
            case is BarChart:
                if module == "GPU" || module == "RAM" || module == "Disk" || module == "Battery" {
                    width = 11 + (Constants.Widget.margin.x*2)
                } else if module == "Sensors" {
                    width = 22 + (Constants.Widget.margin.x*2)
                } else if module == "CPU" {
                    width = 30 + (Constants.Widget.margin.x*2)
                }
            case is StackWidget:
                if module == "Sensors" {
                    width = 25
                } else if module == "Clock" {
                    width = 114
                }
            case is MemoryWidget:
                width = view.bounds.width + 8 + Constants.Widget.spacing*2
            case is BatteryWidget:
                width = view.bounds.width - 3
            default: width = view.bounds.width
            }
            
            let r = NSRect(
                x: -view.frame.origin.x/2,
                y: 0,
                width: width - view.frame.origin.x,
                height: view.bounds.height
            )
            return NSImage(data: view.dataWithPDF(inside: r)) ?? NSImage()
        }
        
        return NSImage()
    }
    
    public func name() -> String {
        switch self {
        case .mini: return localizedString("Mini widget")
        case .lineChart: return localizedString("Line chart widget")
        case .barChart: return localizedString("Bar chart widget")
        case .pieChart: return localizedString("Pie chart widget")
        case .networkChart: return localizedString("Network chart widget")
        case .speed: return localizedString("Speed widget")
        case .battery: return localizedString("Battery widget")
        case .batteryDetails: return localizedString("Battery details widget")
        case .stack: return localizedString("Stack widget")
        case .memory: return localizedString("Memory widget")
        case .label: return localizedString("Label widget")
        case .tachometer: return localizedString("Tachometer widget")
        case .state: return localizedString("State widget")
        case .text: return localizedString("Text widget")
        case .icon: return localizedString("Icon widget")
        default: return ""
        }
    }
}
extension widget_t: CaseIterable {}

public protocol widget_p: NSView {
    var widthHandler: (() -> Void)? { get set }
    var onClick: (() -> Void)? { get set }
    
    func settings() -> NSView
}

open class WidgetWrapper: NSView, widget_p {
    public var type: widget_t
    public var title: String
    public var widthHandler: (() -> Void)? = nil
    public var onClick: (() -> Void)? = nil
    public var shadowSize: CGSize
    internal var queue: DispatchQueue
    
    public init(_ type: widget_t, title: String, frame: NSRect) {
        self.type = type
        self.title = title
        self.shadowSize = frame.size
        self.queue = DispatchQueue(label: "eu.exelban.Stats.WidgetWrapper.\(type.rawValue).\(title)")
        
        super.init(frame: frame)
    }
    
    required public init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
    
    public func setWidth(_ width: CGFloat) {
        var newWidth = width
        if width == 0 || width == 1 {
            newWidth = self.emptyView()
        }
        
        guard self.shadowSize.width != newWidth else { return }
        self.shadowSize.width = newWidth
        
        DispatchQueue.main.async {
            self.setFrameSize(NSSize(width: newWidth, height: self.frame.size.height))
            self.widthHandler?()
        }
    }
    
    public func emptyView() -> CGFloat {
        let size: CGFloat = 15
        let lineWidth = 1 / (NSScreen.main?.backingScaleFactor ?? 1)
        let offset = lineWidth / 2
        let width: CGFloat = (Constants.Widget.margin.x*2) + size + (lineWidth*2)
        
        NSColor.textColor.set()
        
        var circle = NSBezierPath()
        circle = NSBezierPath(ovalIn: CGRect(x: Constants.Widget.margin.x+offset, y: 1+offset, width: size, height: size))
        circle.stroke()
        circle.lineWidth = lineWidth
        
        let line = NSBezierPath()
        line.move(to: NSPoint(x: 3, y: 3.5))
        line.line(to: NSPoint(x: 13.5, y: 14))
        line.lineWidth = lineWidth
        line.stroke()
        
        return width
    }
    
    public func redraw() {
        DispatchQueue.main.async { [weak self] in
            self?.needsDisplay = true
        }
    }
    
    open func settings() -> NSView { return NSView() }
    
    open override func mouseDown(with event: NSEvent) {
        if let f = self.onClick {
            f()
            return
        }
        super.mouseDown(with: event)
    }
}

public class SWidget {
    public let type: widget_t
    public let defaultWidget: widget_t
    public let module: String
    public private(set) lazy var image: NSImage = self.imageProvider()
    
    private let itemLock = NSLock()
    private var _item: widget_p? = nil
    private let itemProvider: (() -> widget_p)?
    
    internal var loadedItem: widget_p? {
        self.itemLock.lock()
        defer { self.itemLock.unlock() }
        return self._item
    }
    
    public var item: widget_p {
        get {
            self.itemLock.lock()
            if let existing = self._item {
                self.itemLock.unlock()
                return existing
            }
            self.itemLock.unlock()
            
            let build: () -> widget_p = {
                self.itemLock.lock()
                if let existing = self._item {
                    self.itemLock.unlock()
                    return existing
                }
                self.itemLock.unlock()
                
                let created = self.itemProvider!()
                self.configureItem(created)
                
                self.itemLock.lock()
                if let existing = self._item {
                    self.itemLock.unlock()
                    return existing
                }
                self._item = created
                self.itemLock.unlock()
                return created
            }
            
            if Thread.isMainThread {
                return build()
            }
            return DispatchQueue.main.sync(execute: build)
        }
        set {
            self.configureItem(newValue)
            self.itemLock.lock()
            self._item = newValue
            self.itemLock.unlock()
        }
    }
    
    public var isActive: Bool {
        get { self.list.contains{ $0 == self.type } }
        set {
            if newValue {
                self.list.append(self.type)
            } else {
                self.list.removeAll{ $0 == self.type }
            }
        }
    }
    
    public var toggleCallback: ((widget_t, Bool) -> Void)? = nil
    public var sizeCallback: (() -> Void)? = nil
    
    public var log: NextLog {
        NextLog.shared.copy(category: self.module)
    }
    public var position: Int {
        get { Store.shared.int(key: "\(self.module)_\(self.type)_position", defaultValue: 0) }
        set { Store.shared.set(key: "\(self.module)_\(self.type)_position", value: newValue) }
    }
    
    private var keepMenuBarPosition: Bool {
       Store.shared.bool(key: "keep_menubar_positions", defaultValue: false)
    }
    
    // `isActive` is read for every widget on every reading; the stored list is still read each time (other widgets
    // of the module change it), but it is only parsed again when the stored string changes.
    private let listKey: String
    private let listLock = NSLock()
    private var parsedList: (raw: String, list: [widget_t])?
    private var list: [widget_t] {
        get {
            let string = Store.shared.string(key: self.listKey, defaultValue: self.defaultWidget.rawValue)
            self.listLock.lock()
            defer { self.listLock.unlock() }
            if let parsed = self.parsedList, parsed.raw == string { return parsed.list }
            let list = string.split(separator: ",").map{ (widget_t(rawValue: String($0)) ?? .unknown)}
            self.parsedList = (string, list)
            return list
        }
        set { Store.shared.set(key: self.listKey, value: newValue.map{ $0.rawValue }.joined(separator: ",")) }
    }
    
    private let imageProvider: () -> NSImage
    private var menuBarItem: NSStatusItem? = nil
    private var originX: CGFloat = 0
    
    public init(_ type: widget_t, defaultWidget: widget_t, module: String, item: widget_p, image: @autoclosure @escaping () -> NSImage) {
        self.type = type
        self.module = module
        self.listKey = "\(module)_widget"
        self._item = item
        self.itemProvider = nil
        self.defaultWidget = defaultWidget
        self.imageProvider = image
        
        self.configureItem(item)
    }
    
    internal init(_ type: widget_t, defaultWidget: widget_t, module: String, itemProvider: @escaping () -> widget_p, image: @autoclosure @escaping () -> NSImage) {
        self.type = type
        self.module = module
        self.listKey = "\(module)_widget"
        self._item = nil
        self.itemProvider = itemProvider
        self.defaultWidget = defaultWidget
        self.imageProvider = image
    }
    
    private func configureItem(_ item: widget_p) {
        self.originX = item.frame.origin.x
        item.widthHandler = { [weak self] in
            self?.sizeCallback?()
            if let s = self, let menuBarItem = s.menuBarItem, let width = s.loadedItem?.frame.width, menuBarItem.length != width {
                menuBarItem.length = width
            }
        }
        item.identifier = NSUserInterfaceItemIdentifier(self.type.rawValue)
    }
    
    internal func releaseItemIfInactive() {
        guard !self.isActive, self.menuBarItem == nil, self.itemProvider != nil else { return }
        self.itemLock.lock()
        let old = self._item
        self._item = nil
        self.itemLock.unlock()
        old?.removeFromSuperview()
    }
    
    // show item in the menu bar
    public func enable() {
        guard self.isActive else { return }
        if Thread.isMainThread {
            _ = self.item
        }
        self.toggleCallback?(self.type, true)
        debug("widget \(self.type.rawValue) enabled", log: self.log)
    }
    
    // remove item from the menu bar
    public func disable() {
        self.toggleCallback?(self.type, false)
        debug("widget \(self.type.rawValue) disabled", log: self.log)
    }
    
    // toggle the widget
    public func toggle(_ state: Bool? = nil) {
        var newState: Bool = !self.isActive
        if let state = state {
            newState = state
        }
        
        if self.isActive == newState {
            return
        }
        
        self.isActive = newState
        
        if !self.isActive {
            self.disable()
        } else {
            self.enable()
        }
        
        NotificationCenter.default.post(name: .toggleWidget, object: nil, userInfo: ["module": self.module])
    }
    
    public func setMenuBarItem(state: Bool) {
        if state {
            DispatchQueue.main.async(execute: {
                guard self.menuBarItem == nil else { return }
                let itemView = self.item
                restoreNSStatusItemPosition(id: "\(self.module)_\(self.type.rawValue)")
                self.menuBarItem = NSStatusBar.system.statusItem(withLength: itemView.frame.width)
                DispatchQueue.main.async(execute: {
                    self.menuBarItem?.autosaveName = "\(self.module)_\(self.type.rawValue)"
                })
                if itemView.frame.origin.x != self.originX {
                    itemView.setFrameOrigin(NSPoint(x: self.originX, y: itemView.frame.origin.y))
                }
                self.menuBarItem?.button?.addSubview(itemView)
                self.menuBarItem?.button?.image = NSImage()
                self.menuBarItem?.button?.toolTip = "\(localizedString(self.module)): \(self.type.name())"
                
                if let item = self.menuBarItem, !item.isVisible {
                    self.menuBarItem?.isVisible = true
                }
                
                self.menuBarItem?.button?.target = self
                self.menuBarItem?.button?.action = #selector(self.togglePopup)
                self.menuBarItem?.button?.sendAction(on: [.leftMouseDown, .rightMouseDown])
            })
        } else {
            let preservePosition = self.keepMenuBarPosition || Store.shared.bool(key: "CombinedModules", defaultValue: false)
            DispatchQueue.main.async(execute: {
                if let item = self.menuBarItem {
                    if preservePosition {
                        saveNSStatusItemPosition(id: "\(self.module)_\(self.type.rawValue)")
                    }
                    NSStatusBar.system.removeStatusItem(item)
                    self.menuBarItem = nil
                }
                self.releaseItemIfInactive()
            })
        }
    }
    
    @objc private func togglePopup() {
        if let item = self.menuBarItem, let window = item.button?.window {
            NotificationCenter.default.post(name: .togglePopup, object: nil, userInfo: [
                "module": self.module,
                "widget": self.type,
                "origin": window.frame.origin,
                "center": window.frame.width/2
            ])
        }
    }
}

public class MenuBar {
    public var callback: (() -> Void)? = nil
    public var widgets: [SWidget] = []
    
    private var moduleName: String
    private var menuBarItem: NSStatusItem? = nil
    private var queue: DispatchQueue
    
    private var combinedModules: Bool {
        Store.shared.bool(key: "CombinedModules", defaultValue: false)
    }
    
    private var _view: MenuBarView? = nil
    public var view: MenuBarView {
        if let v = self._view { return v }
        let v = MenuBarView()
        v.identifier = NSUserInterfaceItemIdentifier(rawValue: self.moduleName)
        self._view = v
        return v
    }
    public var oneView: Bool = false
    public var activeWidgets: [SWidget] {
        self.widgets.filter({ $0.isActive })
    }
    public var sortedWidgets: [widget_t] {
        get {
            var list: [widget_t: Int] = [:]
            self.activeWidgets.forEach { (w: SWidget) in
                list[w.type] = w.position
            }
            return list.sorted { $0.1 < $1.1 }.map{ $0.key }
        }
    }
    
    private var _active: Bool = false
    public var active: Bool {
        get { self.queue.sync { self._active } }
        set { self.queue.sync { self._active = newValue } }
    }
    
    init(moduleName: String) {
        self.moduleName = moduleName
        self.queue = DispatchQueue(label: "eu.exelban.Stats.MenuBar.\(moduleName)")
        self.oneView = Store.shared.bool(key: "\(self.moduleName)_oneView", defaultValue: self.oneView)
        
        if self.combinedModules {
            self.oneView = true
        }
        
        NotificationCenter.default.addObserver(self, selector: #selector(self.listenForOneView), name: .toggleOneView, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(self.listenForWidgetRearrange), name: .widgetRearrange, object: nil)
    }
    
    deinit {
        NotificationCenter.default.removeObserver(self, name: .toggleOneView, object: nil)
        NotificationCenter.default.removeObserver(self, name: .widgetRearrange, object: nil)
    }
    
    public func append(_ widget: SWidget) {
        widget.toggleCallback = { [weak self] (type, state) in
            if let s = self, s.oneView {
                if state, let w = s.activeWidgets.first(where: { $0.type == type }) {
                    DispatchQueue.main.async(execute: {
                        s.recalculateWidth()
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
                            s.view.addWidget(w.item)
                            s.view.recalculate(s.sortedWidgets)
                        }
                    })
                } else {
                    DispatchQueue.main.async(execute: {
                        s._view?.removeWidget(type: type)
                        widget.releaseItemIfInactive()
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
                            s.recalculateWidth()
                            s._view?.recalculate(s.sortedWidgets)
                        }
                    })
                }
            } else {
                widget.setMenuBarItem(state: state)
            }
        }
        widget.sizeCallback = { [weak self] in
            self?.recalculateWidth()
        }
        self.widgets.append(widget)
    }
    
    public func enable() {
        if self.oneView && !self.combinedModules {
            self.setupMenuBarItem(true)
        }
        self.active = true
        self.widgets.forEach{ $0.enable() }
        self.callback?()
    }
    
    public func disable() {
        self.widgets.forEach{ $0.disable() }
        self.active = false
        if self.oneView {
            self.setupMenuBarItem(false)
        }
        self.callback?()
    }
    
    private func setupMenuBarItem(_ state: Bool) {
        DispatchQueue.main.async(execute: {
            if state && self.active {
                guard self.menuBarItem == nil else { return }
                restoreNSStatusItemPosition(id: self.moduleName)
                self.menuBarItem = NSStatusBar.system.statusItem(withLength: 0)
                DispatchQueue.main.async(execute: {
                    self.menuBarItem?.autosaveName = self.moduleName
                })
                self.menuBarItem?.isVisible = true
                
                self.menuBarItem?.button?.addSubview(self.view)
                self.menuBarItem?.button?.image = NSImage()
                self.menuBarItem?.button?.toolTip = "\(localizedString(self.moduleName))"
                self.menuBarItem?.button?.target = self
                self.menuBarItem?.button?.action = #selector(self.togglePopup)
                self.menuBarItem?.button?.sendAction(on: [.leftMouseDown, .rightMouseDown])
                
                self.recalculateWidth()
            } else if let item = self.menuBarItem {
                saveNSStatusItemPosition(id: self.moduleName)
                NSStatusBar.system.removeStatusItem(item)
                self.menuBarItem = nil
            }
        })
    }
    
    private func recalculateWidth() {
        guard self.oneView, self.active else { return }
        
        let w = self.activeWidgets.isEmpty ? 0 : self.activeWidgets.map({ $0.item.frame.width }).reduce(0, +) +
            (CGFloat(self.activeWidgets.count - 1) * Constants.Widget.spacing) +
            Constants.Widget.spacing * 2
        self.menuBarItem?.length = w
        self.view.setFrameOrigin(NSPoint(x: 0, y: 0))
        self.view.setFrameSize(NSSize(width: w, height: Constants.Widget.height))
        
        self.view.recalculate(self.sortedWidgets)
        self.callback?()
    }
    
    @objc private func togglePopup() {
        if let item = self.menuBarItem, let window = item.button?.window {
            NotificationCenter.default.post(name: .togglePopup, object: nil, userInfo: [
                "module": self.moduleName,
                "origin": window.frame.origin,
                "center": window.frame.width/2
            ])
        }
    }
    
    @objc private func listenForOneView(_ notification: Notification) {
        if notification.userInfo?["module"] as? String == nil {
            self.toggleOneView()
        } else if let name = notification.userInfo?["module"] as? String, name == self.moduleName, self.active {
            self.toggleOneView()
        }
    }
    
    private func toggleOneView() {
        self.activeWidgets.forEach { (w: SWidget) in
            w.disable()
        }
        
        if self.combinedModules {
            self.oneView = true
            self.setupMenuBarItem(false)
        } else {
            self.oneView = Store.shared.bool(key: "\(self.moduleName)_oneView", defaultValue: false)
            self.setupMenuBarItem(self.oneView && self.active)
        }
        
        guard self.active else { return }
        
        self.activeWidgets.forEach { (w: SWidget) in
            w.enable()
        }
    }
    
    @objc private func listenForWidgetRearrange(_ notification: Notification) {
        guard let name = notification.userInfo?["module"] as? String, name == self.moduleName else {
            return
        }
        self._view?.recalculate(self.sortedWidgets)
    }
}

public class MenuBarView: NSView {
    init() {
        super.init(frame: NSRect.zero)
    }
    
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
    
    public func addWidget(_ view: NSView) {
        self.addSubview(view)
    }
    
    public func removeWidget(type: widget_t) {
        if let view = self.subviews.first(where: { $0.identifier == NSUserInterfaceItemIdentifier(type.rawValue) }) {
            view.removeFromSuperview()
        }
    }
    
    public func recalculate(_ list: [widget_t] = []) {
        var x: CGFloat = Constants.Widget.spacing
        list.forEach { (type: widget_t) in
            if let view = self.subviews.first(where: { $0.identifier == NSUserInterfaceItemIdentifier(type.rawValue) }) {
                view.setFrameOrigin(NSPoint(x: x, y: view.frame.origin.y))
                x = view.frame.origin.x + view.frame.width + Constants.Widget.spacing
            }
        }
    }
}
