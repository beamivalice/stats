//
//  main.swift
//  Memory
//
//  Created by Serhiy Mytrovtsiy on 12/04/2020.
//  Using Swift 5.0.
//  Running on macOS 10.15.
//
//  Copyright © 2020 Serhiy Mytrovtsiy. All rights reserved.
//

import Cocoa
import Kit

public struct RAM_Usage: Codable, RemoteType {
    var total: Double
    var used: Double
    var free: Double
    
    var active: Double
    var inactive: Double
    var wired: Double
    var compressed: Double
    
    var app: Double
    var cache: Double
    
    var swap: Swap
    var pressure: Pressure
    
    var swapins: Int64
    var swapouts: Int64
    
    public var usage: Double {
        get { Double((self.total - self.free) / self.total) }
    }
    
    public func remote() -> String? {
        guard let total = Int64(exactly: self.total),
              let used = Int64(exactly: self.used),
              let swap = Int64(exactly: self.swap.used) else { return nil }
        let string = "\(total),\(used),,\(swap)$"
        return string
    }
}

public struct Swap: Codable {
    var total: Double
    var used: Double
    var free: Double
}

public struct Pressure: Codable {
    let level: Int
    let value: RAMPressure
    let percentage: Int?
}

public class RAM: Module {
    private var popupView: Popup? = nil
    private var settingsView: Settings? = nil
    private var portalView: Portal? = nil
    private var notificationsView: Notifications? = nil
    private var previewView: Preview? = nil
    
    private var usageReader: UsageReader? = nil
    private var processReader: ProcessReader? = nil
    
    private var splitValueState: Bool {
        return Store.shared.bool(key: "\(self.config.name)_splitValue", defaultValue: false)
    }
    private var appColor: NSColor {
        let color = SColor.secondBlue
        let key = Store.shared.string(key: "\(self.config.name)_appColor", defaultValue: color.key)
        if let c = SColor.fromString(key).additional as? NSColor {
            return c
        }
        return color.additional as! NSColor
    }
    private var wiredColor: NSColor {
        let color = SColor.secondOrange
        let key = Store.shared.string(key: "\(self.config.name)_wiredColor", defaultValue: color.key)
        if let c = SColor.fromString(key).additional as? NSColor {
            return c
        }
        return color.additional as! NSColor
    }
    private var compressedColor: NSColor {
        let color = SColor.pink
        let key = Store.shared.string(key: "\(self.config.name)_compressedColor", defaultValue: color.key)
        if let c = SColor.fromString(key).additional as? NSColor {
            return c
        }
        return color.additional as! NSColor
    }
    
    private var textValue: String {
        Store.shared.string(key: "\(self.name)_textWidgetValue", defaultValue: "$mem.used/$mem.total ($pressure.value)")
    }
    
    private var systemWidgetsUpdatesState: Bool {
        self.userDefaults?.bool(forKey: "systemWidgetsUpdates_state") ?? false
    }
    
    public override var supportsPortal: Bool { true }
    
    public init() {
        super.init(moduleType: .RAM)
    }
    
    public override func makePopup() -> Popup_p? { self.ensurePopupView() }
    public override func makeSettings() -> Settings_v? { self.ensureSettingsView() }
    public override func makePortal() -> Portal_p? { self.ensurePortalView() }
    public override func makeNotifications() -> NotificationsWrapper? { self.ensureNotificationsView() }
    public override func makePreview() -> PreviewWrapper? { self.ensurePreviewView() }
    
    private func ensurePopupView() -> Popup {
        if let view = self.popupView { return view }
        let view = Popup(.RAM)
        self.popupView = view
        return view
    }
    
    private func ensureSettingsView() -> Settings {
        if let view = self.settingsView { return view }
        let view = Settings(.RAM)
        view.callback = { [weak self] in
            self?.usageReader?.read()
        }
        view.setInterval = { [weak self] value in
            self?.processReader?.read()
            self?.usageReader?.setInterval(value)
        }
        view.setTopInterval = { [weak self] value in
            self?.processReader?.setInterval(value)
        }
        view.callbackWhenUpdateNumberOfProcesses = { [weak self] in
            self?.popupView?.numberOfProcessesUpdated()
            self?.previewView?.numberOfProcessesUpdated()
            DispatchQueue.global(qos: .background).async {
                self?.processReader?.read()
            }
        }
        self.settingsView = view
        return view
    }
    
    private func ensurePortalView() -> Portal {
        if let view = self.portalView { return view }
        let view = Portal(.RAM, height: 80)
        view.ensureLoaded()
        if let value = self.usageReader?.value {
            view.callback(value)
        }
        self.portalView = view
        return view
    }
    
    private func ensureNotificationsView() -> Notifications {
        if let view = self.notificationsView { return view }
        let view = Notifications(.RAM)
        self.notificationsView = view
        return view
    }
    
    private func ensurePreviewView() -> Preview {
        if let view = self.previewView { return view }
        let view = Preview(.RAM)
        if let value = self.usageReader?.value { view.loadCallback(value) }
        if let list = self.processReader?.value { view.processCallback(list) }
        self.previewView = view
        return view
    }
    
    public override func setupReaders() {
        _ = self.ensurePopupView()
        if Notifications.hasConfiguredNotifications() {
            _ = self.ensureNotificationsView()
        }
        
        self.usageReader = UsageReader(.RAM) { [weak self] value in
            self?.loadCallback(value)
        }
        self.processReader = ProcessReader(.RAM) { [weak self] value in
            if let list = value {
                self?.popupView?.processCallback(list)
                self?.previewView?.processCallback(list)
            }
        }
        
        self.setReaders([self.usageReader, self.processReader])
    }
    
    private func loadCallback(_ raw: RAM_Usage?) {
        guard let value = raw, self.enabled else { return }
        
        self.popupView?.loadCallback(value)
        self.portalView?.callback(value)
        self.notificationsView?.loadCallback(value)
        self.previewView?.loadCallback(value)
        self.summaryCallback(value.usage)
        
        let total: Double = value.total == 0 ? 1 : value.total
        self.menuBar.widgets.filter{ $0.isActive }.forEach { (w: SWidget) in
            switch w.item {
            case let widget as Mini:
                widget.setValue(value.usage)
                widget.setPressure(value.pressure.value)
            case let widget as LineChart:
                widget.setValue(value.usage)
                widget.setPressure(value.pressure.value)
            case let widget as BarChart:
                if self.splitValueState {
                    widget.setValue([[
                        ColorValue(value.app/total, color: self.appColor),
                        ColorValue(value.wired/total, color: self.wiredColor),
                        ColorValue(value.compressed/total, color: self.compressedColor)
                    ]])
                } else {
                    widget.setValue([[ColorValue(value.usage)]])
                    widget.setColorZones((0.8, 0.95))
                    widget.setPressure(value.pressure.value)
                }
            case let widget as PieChart:
                widget.setValue([
                    ColorValue(value.app/total, color: self.appColor),
                    ColorValue(value.wired/total, color: self.wiredColor),
                    ColorValue(value.compressed/total, color: self.compressedColor)
                ])
            case let widget as MemoryWidget:
                let free = Units(bytes: Int64(value.free)).getReadableMemory(style: .memory)
                let used = Units(bytes: Int64(value.used)).getReadableMemory(style: .memory)
                widget.setValue((free, used), usedPercentage: value.usage)
                widget.setPressure(value.pressure.value)
            case let widget as Tachometer:
                widget.setValue([
                    ColorValue(value.app/total, color: self.appColor),
                    ColorValue(value.wired/total, color: self.wiredColor),
                    ColorValue(value.compressed/total, color: self.compressedColor)
                ])
            case let widget as TextWidget:
                var text = "\(self.textValue)"
                let pairs = TextWidget.parseText(text)
                pairs.forEach { pair in
                    var replacement: String? = nil
                    
                    switch pair.key {
                    case "$mem":
                        switch pair.value {
                        case "total": replacement = Units(bytes: Int64(value.total)).getReadableMemory(style: .memory)
                        case "used": replacement = Units(bytes: Int64(value.used)).getReadableMemory(style: .memory)
                        case "free": replacement = Units(bytes: Int64(value.free)).getReadableMemory(style: .memory)
                        case "active": replacement = Units(bytes: Int64(value.active)).getReadableMemory(style: .memory)
                        case "inactive": replacement = Units(bytes: Int64(value.inactive)).getReadableMemory(style: .memory)
                        case "wired": replacement = Units(bytes: Int64(value.wired)).getReadableMemory(style: .memory)
                        case "compressed": replacement = Units(bytes: Int64(value.compressed)).getReadableMemory(style: .memory)
                        case "app": replacement = Units(bytes: Int64(value.app)).getReadableMemory(style: .memory)
                        case "cache": replacement = Units(bytes: Int64(value.cache)).getReadableMemory(style: .memory)
                        case "swapins": replacement = "\(value.swapins)"
                        case "swapouts": replacement = "\(value.swapouts)"
                        default: return
                        }
                    case "$swap":
                        switch pair.value {
                        case "total": replacement = Units(bytes: Int64(value.swap.total)).getReadableMemory(style: .memory)
                        case "used": replacement = Units(bytes: Int64(value.swap.used)).getReadableMemory(style: .memory)
                        case "free": replacement = Units(bytes: Int64(value.swap.free)).getReadableMemory(style: .memory)
                        default: return
                        }
                    case "$pressure":
                        switch pair.value {
                        case "level": replacement = "\(value.pressure.level)"
                        case "value": replacement = value.pressure.value.rawValue
                        case "percentage": replacement = value.pressure.percentage.map { "\($0)%" } ?? "-"
                        default: return
                        }
                    default: return
                    }
                    
                    if let replacement {
                        let key = pair.value.isEmpty ? pair.key : "\(pair.key).\(pair.value)"
                        text = text.replacingOccurrences(of: key, with: replacement)
                    }
                }
                widget.setValue(text)
            case let widget as DotWidget: widget.setValue(value.pressure.value.pressureColor())
            default: break
            }
        }
        
        if self.systemWidgetsUpdatesState {
            SystemWidgetUpdates.shared.update(value, key: "RAM@UsageReader", kinds: [RAM_entry.kind, "UnitedWidget"], defaults: self.userDefaults)
        }
    }
}
