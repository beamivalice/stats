//
//  main.swift
//  CPU
//
//  Created by Serhiy Mytrovtsiy on 09/04/2020.
//  Copyright © 2020 Serhiy Mytrovtsiy. All rights reserved.
//

import Cocoa
import Kit

public struct CPU_Load: Codable, RemoteType {
    public var totalUsage: Double = 0
    var usagePerCore: [Double] = []
    var usageECores: Double? = nil
    var usagePCores: Double? = nil
    var usageSCores: Double? = nil
    
    var systemLoad: Double = 0
    var userLoad: Double = 0
    var idleLoad: Double = 0
    
    public func remote() -> String? {
        var string = "1,1,\((self.totalUsage * 10000).rounded() / 10000),\(self.usagePerCore.count)"
        for c in self.usagePerCore {
            string += ",\((c * 10000).rounded() / 10000)"
        }
        string += "$"
        return string
    }
}

public struct CPU_Frequency: Codable {
    var value: Double? = nil
    var eCore: Double? = nil
    var pCore: Double? = nil
    var sCore: Double? = nil
}

public struct CPU_Limit: Codable {
    var scheduler: Int = 0
    var cpus: Int = 0
    var speed: Int = 0
}

public struct CPU_AverageLoad: Codable, RemoteType {
    var load1: Double = 0
    var load5: Double = 0
    var load15: Double = 0
    
    public func remote() -> String? {
        let string = "1,1,\(self.load1),\(self.load5),\(self.load15)$"
        return string
    }
}

public class CPU: Module {
    private var popupView: Popup? = nil
    private var settingsView: Settings? = nil
    private var portalView: Portal? = nil
    private var notificationsView: Notifications? = nil
    private var previewView: Preview? = nil
    
    private var loadReader: LoadReader? = nil
    private var processReader: ProcessReader? = nil
    private var temperatureReader: TemperatureReader? = nil
    private var frequencyReader: FrequencyReader? = nil
    private var limitReader: LimitReader? = nil
    private var averageLoadReader: AverageLoadReader? = nil
    
    private var usagePerCoreState: Bool {
        Store.shared.bool(key: "\(self.config.name)_usagePerCore", defaultValue: false)
    }
    private var splitValueState: Bool {
        Store.shared.bool(key: "\(self.config.name)_splitValue", defaultValue: false)
    }
    private var groupByClustersState: Bool {
        Store.shared.bool(key: "\(self.config.name)_clustersGroup", defaultValue: false)
    }
    private var systemColor: NSColor {
        let color = SColor.secondRed
        let key = Store.shared.string(key: "\(self.config.name)_systemColor", defaultValue: color.key)
        if let c = SColor.fromString(key).additional as? NSColor {
            return c
        }
        return color.additional as! NSColor
    }
    private var userColor: NSColor {
        let color = SColor.secondBlue
        let key = Store.shared.string(key: "\(self.config.name)_userColor", defaultValue: color.key)
        if let c = SColor.fromString(key).additional as? NSColor {
            return c
        }
        return color.additional as! NSColor
    }
    
    private var eCoresColor: NSColor {
        let color = SColor.teal
        let key = Store.shared.string(key: "\(self.config.name)_eCoresColor", defaultValue: color.key)
        if let c = SColor.fromString(key).additional as? NSColor {
            return c
        }
        return color.additional as! NSColor
    }
    private var pCoresColor: NSColor {
        let color = SColor.indigo
        let key = Store.shared.string(key: "\(self.config.name)_pCoresColor", defaultValue: color.key)
        if let c = SColor.fromString(key).additional as? NSColor {
            return c
        }
        return color.additional as! NSColor
    }
    private var sCoresColor: NSColor {
        let color = SColor.orange
        let key = Store.shared.string(key: "\(self.config.name)_sCoresColor", defaultValue: color.key)
        if let c = SColor.fromString(key).additional as? NSColor {
            return c
        }
        return color.additional as! NSColor
    }
    
    private var systemWidgetsUpdatesState: Bool {
        self.userDefaults?.bool(forKey: "systemWidgetsUpdates_state") ?? false
    }
    
    public override var supportsPortal: Bool { true }
    
    public init() {
        super.init(moduleType: .CPU)
    }
    
    public override func makePopup() -> Popup_p? { self.ensurePopupView() }
    public override func makeSettings() -> Settings_v? { self.ensureSettingsView() }
    public override func makePortal() -> Portal_p? { self.ensurePortalView() }
    public override func makeNotifications() -> NotificationsWrapper? { self.ensureNotificationsView() }
    public override func makePreview() -> PreviewWrapper? { self.ensurePreviewView() }
    
    private func ensurePopupView() -> Popup {
        if let view = self.popupView { return view }
        let view = Popup(.CPU)
        self.popupView = view
        return view
    }
    
    private func ensureSettingsView() -> Settings {
        if let view = self.settingsView { return view }
        let view = Settings(.CPU)
        view.callback = { [weak self] in
            self?.loadReader?.read()
        }
        view.callbackWhenUpdateNumberOfProcesses = { [weak self] in
            guard let self else { return }
            self.popupView?.numberOfProcessesUpdated()
            self.previewView?.numberOfProcessesUpdated()
            DispatchQueue.global(qos: .background).async { [weak self] in
                self?.processReader?.read()
            }
        }
        view.setInterval = { [weak self] value in
            self?.loadReader?.setInterval(value)
        }
        view.setTopInterval = { [weak self] value in
            self?.processReader?.setInterval(value)
        }
        self.settingsView = view
        return view
    }
    
    private func ensurePortalView() -> Portal {
        if let view = self.portalView { return view }
        let view = Portal(.CPU, height: 120)
        view.ensureLoaded()
        if let value = self.loadReader?.value {
            view.callback(value)
        }
        self.portalView = view
        return view
    }
    
    private func ensureNotificationsView() -> Notifications {
        if let view = self.notificationsView { return view }
        let view = Notifications(.CPU)
        self.notificationsView = view
        return view
    }
    
    private func ensurePreviewView() -> Preview {
        if let view = self.previewView { return view }
        let view = Preview(.CPU)
        if let value = self.loadReader?.value { view.loadCallback(value) }
        if let value = self.averageLoadReader?.value { view.averageCallback(value) }
        if let value = self.frequencyReader?.value { view.frequencyCallback(value) }
        if let value = self.processReader?.value { view.processCallback(value) }
        self.previewView = view
        return view
    }
    
    public override func setupReaders() {
        _ = self.ensurePopupView()
        if Notifications.hasConfiguredNotifications() {
            _ = self.ensureNotificationsView()
        }
        
        self.loadReader = LoadReader(.CPU) { [weak self] value in
            self?.loadCallback(value)
        }
        self.processReader = ProcessReader(.CPU) { [weak self] value in
            self?.popupView?.processCallback(value)
            self?.previewView?.processCallback(value)
        }
        self.averageLoadReader = AverageLoadReader(.CPU, popup: true) { [weak self] value in
            self?.popupView?.averageCallback(value)
            self?.previewView?.averageCallback(value)
        }
        self.temperatureReader = TemperatureReader(.CPU, popup: true) { [weak self] value in
            self?.popupView?.temperatureCallback(value)
        }
        
        #if arch(x86_64)
        self.limitReader = LimitReader(.CPU, popup: true) { [weak self] value in
            self?.popupView?.limitCallback(value)
        }
        #else
        self.frequencyReader = FrequencyReader(.CPU) { [weak self] value in
            self?.popupView?.frequencyCallback(value)
            self?.previewView?.frequencyCallback(value)
        }
        #endif
        
        self.setReaders([
            self.loadReader,
            self.processReader,
            self.temperatureReader,
            self.frequencyReader,
            self.limitReader,
            self.averageLoadReader
        ])
    }
    
    private func loadCallback(_ raw: CPU_Load?) {
        guard let value = raw, self.enabled else { return }
        
        self.popupView?.loadCallback(value)
        self.portalView?.callback(value)
        self.notificationsView?.loadCallback(value)
        self.previewView?.loadCallback(value)
        self.summaryCallback(value.totalUsage)
        
        self.menuBar.widgets.filter{ $0.isActive }.forEach { [self] (w: SWidget) in
            switch w.item {
            case let widget as Mini: widget.setValue(value.totalUsage)
            case let widget as LineChart: widget.setValue(value.totalUsage)
            case let widget as BarChart:
                var val: [[ColorValue]] = [[ColorValue(value.totalUsage)]]
                let cores = SystemKit.shared.device.info.cpu?.cores ?? []
                
                if self.usagePerCoreState {
                    if widget.colorState == .cluster {
                        val = []
                        for (i, v) in value.usagePerCore.enumerated() {
                            let core = cores.first(where: {$0.id == i })
                            let color = core?.type == .efficiency ? self.eCoresColor : core?.type == .super ? self.sCoresColor : self.pCoresColor
                            val.append([ColorValue(v, color: color)])
                        }
                    } else {
                        val = value.usagePerCore.map({ [ColorValue($0)] })
                    }
                } else if self.splitValueState {
                    val = [[
                        ColorValue(value.systemLoad, color: self.systemColor),
                        ColorValue(value.userLoad, color: self.userColor)
                    ]]
                } else if self.groupByClustersState {
                    var clusters: [[ColorValue]] = []
                    var clustersPlain: [[ColorValue]] = []
                    
                    if let e = value.usageECores {
                        clusters.append([ColorValue(e, color: self.eCoresColor)])
                        clustersPlain.append([ColorValue(e)])
                    }
                    if let p = value.usagePCores {
                        clusters.append([ColorValue(p, color: self.pCoresColor)])
                        clustersPlain.append([ColorValue(p)])
                    }
                    if let s = value.usageSCores {
                        clusters.append([ColorValue(s, color: self.sCoresColor)])
                        clustersPlain.append([ColorValue(s)])
                    }
                    
                    if !clusters.isEmpty {
                        val = widget.colorState == .cluster ? clusters : clustersPlain
                    }
                }
                widget.setValue(val)
            case let widget as PieChart:
                widget.setValue([
                    ColorValue(value.systemLoad, color: self.systemColor),
                    ColorValue(value.userLoad, color: self.userColor)
                ])
            case let widget as Tachometer:
                widget.setValue([
                    ColorValue(value.systemLoad, color: self.systemColor),
                    ColorValue(value.userLoad, color: self.userColor)
                ])
            default: break
            }
        }
        
        if self.systemWidgetsUpdatesState {
            SystemWidgetUpdates.shared.update(value, key: "CPU@LoadReader", kinds: [CPU_entry.kind, "UnitedWidget"], defaults: self.userDefaults)
        }
    }
}
