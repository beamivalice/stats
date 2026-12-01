//
//  notifications.swift
//  Sensors
//
//  Created by Serhiy Mytrovtsiy on 05/12/2023
//  Using Swift 5.0
//  Running on macOS 14.1
//
//  Copyright © 2023 Serhiy Mytrovtsiy. All rights reserved.
//

import Cocoa
import Kit

class Notifications: NotificationsWrapper {
    private var unknownSensorsState: Bool {
        Store.shared.bool(key: "Sensors_unknown", defaultValue: false)
    }
    
    private let temperatureList: [String] = ["30", "35", "40", "45", "50", "55", "60", "65", "70", "75", "80", "85", "90", "96", "100", "105", "110"]
    
    private let lock = NSLock()
    private var thresholds: [String: Double] = [:]
    private var sensors: [Sensor_p] = []
    private var uiBuilt: Bool = false
    
    internal var onThresholdsChange: (() -> Void)? = nil
    
    internal static func hasConfiguredNotifications(in sensors: [Sensor_p]) -> Bool {
        let unknownEnabled = Store.shared.bool(key: "Sensors_unknown", defaultValue: false)
        for s in sensors where s.type == .fan || s.type == .temperature {
            if !unknownEnabled && s.group == .unknown { continue }
            if !s.notificationThreshold.isEmpty { return true }
        }
        return false
    }
    
    public init(_ module: ModuleType) {
        super.init(module)
    }
    
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
    
    public override func loadUI() {
        if !self.uiBuilt {
            self.rebuildUI()
        }
    }
    
    public override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if self.window != nil {
            if !self.uiBuilt {
                self.rebuildUI()
            }
        } else {
            self.clearUI()
        }
    }
    
    private func clearUI() {
        self.uiBuilt = false
        guard !self.subviews.isEmpty else { return }
        self.subviews.forEach { $0.removeFromSuperview() }
    }
    
    private func buildTemperatureLevels() -> [KeyValue_t] {
        let unit = UnitTemperature.current
        var levels: [KeyValue_t] = [KeyValue_t(key: "", value: "Disabled")]
        levels.reserveCapacity(self.temperatureList.count + 1)
        for p in self.temperatureList {
            if let v = Double(p) {
                levels.append(KeyValue_t(key: p, value: Sensor.formatTemperature(v, unit: unit, fractionDigits: 0)))
            }
        }
        return levels
    }
    
    internal func activeSensorKeys() -> Set<String> {
        self.lock.lock()
        defer { self.lock.unlock() }
        guard !self.thresholds.isEmpty else { return [] }
        return Set(self.thresholds.keys)
    }
    
    internal func setup(_ values: [Sensor_p]? = nil) {
        guard var values = values else { return }
        values = values.filter({ $0.type == .fan || $0.type == .temperature })
        if !self.unknownSensorsState {
            values = values.filter({ $0.group != .unknown })
        }
        self.sensors = values
        self.initIDs(values.map { $0.key })
        
        var cachedThresholds: [String: Double] = [:]
        for s in values {
            let raw = s.notificationThreshold
            if !raw.isEmpty, let threshold = Double(raw) {
                cachedThresholds[s.key] = threshold
            }
        }
        self.lock.lock()
        self.thresholds = cachedThresholds
        self.lock.unlock()
        
        if self.window != nil {
            self.rebuildUI()
        } else {
            self.clearUI()
        }
    }
    
    private func rebuildUI() {
        self.subviews.forEach { $0.removeFromSuperview() }
        let values = self.sensors
        guard !values.isEmpty else {
            self.uiBuilt = false
            return
        }
        self.uiBuilt = true
        
        let temperatureLevels = self.buildTemperatureLevels()
        
        var types: [SensorType] = []
        values.forEach { (s: Sensor_p) in
            if !types.contains(s.type) {
                types.append(s.type)
            }
        }
        
        types.forEach { (typ: SensorType) in
            let filtered = values.filter { $0.type == typ }
            var groups: [SensorGroup] = []
            filtered.forEach { (s: Sensor_p) in
                if !groups.contains(s.group) {
                    groups.append(s.group)
                }
            }
            
            let section = PreferencesSection(title: localizedString(typ.rawValue))
            groups.forEach { (group: SensorGroup) in
                filtered.filter { $0.group == group }.forEach { (s: Sensor_p) in
                    let btn = self.selectView(
                        action: #selector(self.changeSensorNotificaion),
                        items: s.type == .temperature ? temperatureLevels : notificationLevels,
                        selected: s.notificationThreshold
                    )
                    btn.identifier = NSUserInterfaceItemIdentifier(rawValue: s.key)
                    section.add(PreferencesRow(localizedString(s.name), component: btn))
                }
            }
            self.addArrangedSubview(section)
        }
    }
    
    internal func usageCallback(_ values: [Sensor_p]) {
        self.lock.lock()
        if self.thresholds.isEmpty {
            self.lock.unlock()
            return
        }
        let activeThresholds = self.thresholds
        self.lock.unlock()
        
        let title = localizedString("Sensor threshold")
        for s in values {
            if let threshold = activeThresholds[s.key] {
                let subtitle = localizedString("\(localizedString(s.name)): \(s.formattedPopupValue)")
                self.checkDouble(id: s.key, value: s.value, threshold: threshold, title: title, subtitle: subtitle)
            }
        }
    }
    
    @objc private func changeSensorNotificaion(_ sender: NSMenuItem) {
        guard let id = sender.identifier, let key = sender.representedObject as? String else { return }
        Store.shared.set(key: "sensor_\(id.rawValue)_notification", value: key)
        
        self.lock.lock()
        if !key.isEmpty, let threshold = Double(key) {
            self.thresholds[id.rawValue] = threshold
        } else {
            self.thresholds.removeValue(forKey: id.rawValue)
        }
        self.lock.unlock()
        
        self.onThresholdsChange?()
    }
}
