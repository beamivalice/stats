//
//  main.swift
//  Sensors
//
//  Created by Serhiy Mytrovtsiy on 17/06/2020.
//  Using Swift 5.0.
//  Running on macOS 10.15.
//
//  Copyright © 2020 Serhiy Mytrovtsiy. All rights reserved.
//

import Cocoa
import Kit

public class Sensors: Module {
    private var sensorsReader: SensorsReader?
    private var popupView: Popup? = nil
    private var settingsView: Settings? = nil
    private var portalView: Portal? = nil
    private var notificationsView: Notifications? = nil
    
    private let stateLock = NSLock()
    private var _selectedSensor: String
    private var _fanValueState: FanValue
    private var _enabledSensorKeys: Set<String> = []
    private var _enabledFanKeys: Set<String> = []
    private var _isSettingsOpen: Bool = false
    
    public override var supportsPortal: Bool { true }
    
    public init() {
        let initialSelected = Store.shared.string(key: "\(ModuleType.sensors.stringValue)_sensor", defaultValue: "Average System Total")
        let initialFanValue = FanValue(rawValue: Store.shared.string(key: "\(ModuleType.sensors.stringValue)_fanValue", defaultValue: "percentage")) ?? .percentage
        self._selectedSensor = initialSelected
        self._fanValueState = initialFanValue
        
        super.init(moduleType: .sensors)
        guard self.available else { return }
        
        NotificationCenter.default.addObserver(self, selector: #selector(self.handleWindowOpen), name: .openWindow, object: nil)
    }
    
    deinit {
        NotificationCenter.default.removeObserver(self, name: .openWindow, object: nil)
    }
    
    public override func makePopup() -> Popup_p? { self.ensurePopupView() }
    public override func makeSettings() -> Settings_v? { self.ensureSettingsView() }
    public override func makePortal() -> Portal_p? { self.ensurePortalView() }
    public override func makeNotifications() -> NotificationsWrapper? { self.ensureNotificationsView() }
    
    private func ensurePopupView() -> Popup {
        if let view = self.popupView { return view }
        let view = Popup()
        view.onVisibilityChange = { [weak self] visible in
            guard let self, self.enabled else { return }
            if visible {
                self.sensorsReader?.refreshAsync()
            } else {
                self.sensorsReader?.cancelPendingFollowUp()
            }
        }
        if let sensors = self.sensorsReader?.list.sensors {
            view.setup(sensors)
        }
        self.stateLock.lock()
        self.popupView = view
        self.stateLock.unlock()
        return view
    }
    
    private func ensureSettingsView() -> Settings {
        if let view = self.settingsView { return view }
        let view = Settings(.sensors)
        view.callback = { [weak self] in
            self?.sensorsReader?.refreshAsync()
        }
        view.onSensorToggle = { [weak self] key, enabled in
            self?.updateEnabledSensor(key: key, enabled: enabled)
        }
        view.onFanValueChange = { [weak self] value in
            self?.stateLock.lock()
            self?._fanValueState = value
            self?.stateLock.unlock()
        }
        view.setInterval = { [weak self] value in
            self?.sensorsReader?.setInterval(value)
        }
        view.HIDcallback = { [weak self] in
            DispatchQueue.global(qos: .background).async {
                self?.sensorsReader?.HIDCallback()
                let sensors = self?.sensorsReader?.list.sensors
                self?.refreshEnabledSensors(from: sensors)
                DispatchQueue.main.async {
                    guard let self else { return }
                    self.popupView?.setup(sensors)
                    self.portalView?.setup(sensors)
                    self.settingsView?.setList(sensors)
                    if let sensors, self.notificationsView == nil, Notifications.hasConfiguredNotifications(in: sensors) {
                        _ = self.ensureNotificationsView()
                    } else {
                        self.notificationsView?.setup(sensors)
                    }
                }
            }
        }
        view.unknownCallback = { [weak self] in
            DispatchQueue.global(qos: .background).async {
                self?.sensorsReader?.unknownCallback()
                let sensors = self?.sensorsReader?.list.sensors
                self?.refreshEnabledSensors(from: sensors)
                DispatchQueue.main.async {
                    guard let self else { return }
                    self.popupView?.setup(sensors)
                    self.portalView?.setup(sensors)
                    self.settingsView?.setList(sensors)
                    if let sensors, self.notificationsView == nil, Notifications.hasConfiguredNotifications(in: sensors) {
                        _ = self.ensureNotificationsView()
                    } else {
                        self.notificationsView?.setup(sensors)
                    }
                }
            }
        }
        view.selectedHandler = { [weak self] value in
            self?.stateLock.lock()
            self?._selectedSensor = value
            self?.stateLock.unlock()
            self?.sensorsReader?.refreshAsync()
        }
        if let sensors = self.sensorsReader?.list.sensors {
            view.setList(sensors)
        }
        self.settingsView = view
        return view
    }
    
    private func ensurePortalView() -> Portal {
        if let view = self.portalView { return view }
        let view = Portal(.sensors)
        view.ensureLoaded()
        view.onVisibilityChange = { [weak self] visible in
            guard let self, self.enabled else { return }
            if visible {
                self.sensorsReader?.refreshAsync()
            } else {
                self.sensorsReader?.cancelPendingFollowUp()
            }
        }
        if let sensors = self.sensorsReader?.list.sensors {
            view.setup(sensors)
        }
        self.stateLock.lock()
        self.portalView = view
        self.stateLock.unlock()
        return view
    }
    
    private func ensureNotificationsView() -> Notifications {
        if let view = self.notificationsView { return view }
        let view = Notifications(.sensors)
        view.onThresholdsChange = { [weak self] in
            self?.sensorsReader?.refreshAsync()
        }
        if let sensors = self.sensorsReader?.list.sensors {
            view.setup(sensors)
        }
        self.stateLock.lock()
        self.notificationsView = view
        self.stateLock.unlock()
        return view
    }
    
    private static func needsEagerFanControl(in sensors: [Sensor_p]) -> Bool {
        guard Store.shared.bool(key: "Sensors_speed", defaultValue: false) else { return false }
        return sensors.contains { s in
            if let fan = s as? Fan, !fan.isComputed, let mode = fan.customMode, !mode.isAutomatic {
                return true
            }
            return false
        }
    }
    
    public override func setupReaders() {
        self.sensorsReader = SensorsReader { [weak self] value in
            self?.usageCallback(value)
        }
        
        let initialSensors = self.sensorsReader?.list.sensors
        self.refreshEnabledSensors(from: initialSensors)
        
        self.sensorsReader?.pollScope = { [weak self] in
            guard let self else { return .selective(keys: [], includeAllFans: false) }
            
            self.stateLock.lock()
            let settingsOpen = self._isSettingsOpen
            let selectedSensor = self._selectedSensor
            let enabledKeys = self._enabledSensorKeys
            let enabledFanKeys = self._enabledFanKeys
            let popup = self.popupView
            let portal = self.portalView
            let notifications = self.notificationsView
            self.stateLock.unlock()
            
            if self.isPopupVisible || (popup?.isVisible ?? false) || self.isSettingsVisible || settingsOpen || (portal?.isVisible ?? false) {
                return .all
            }
            if SystemStats.shared.isAuthorized && SystemStats.shared.monitoring && SystemStats.shared.isMonitoringEnabled(for: ModuleType.sensors.stringValue) {
                return .all
            }
            
            var keys = notifications?.activeSensorKeys() ?? []
            var includeAllFans = false
            
            for widget in self.menuBar.widgets where widget.isActive {
                switch widget.type {
                case .mini:
                    keys.insert(selectedSensor)
                case .stack:
                    keys.formUnion(enabledKeys)
                case .barChart:
                    keys.formUnion(enabledFanKeys)
                case .icon:
                    includeAllFans = true
                default:
                    break
                }
            }
            
            return .selective(keys: keys, includeAllFans: includeAllFans)
        }
        
        if let initialSensors {
            if Self.needsEagerFanControl(in: initialSensors) {
                _ = self.ensurePopupView()
            }
            if Notifications.hasConfiguredNotifications(in: initialSensors) {
                _ = self.ensureNotificationsView()
            }
            self.settingsView?.setList(initialSensors)
            self.popupView?.setup(initialSensors)
            self.portalView?.setup(initialSensors)
            self.notificationsView?.setup(initialSensors)
        }
        
        self.setReaders([self.sensorsReader])
    }
    
    @objc private func handleWindowOpen(_ notification: Notification) {
        guard let state = notification.userInfo?["state"] as? Bool else { return }
        let isSensors = state && (notification.userInfo?["module"] as? String == self.config.name)
        
        self.stateLock.lock()
        let changed = self._isSettingsOpen != isSensors
        self._isSettingsOpen = isSensors
        self.stateLock.unlock()
        
        guard changed, self.enabled else { return }
        if isSensors {
            self.sensorsReader?.refreshAsync()
        } else {
            self.sensorsReader?.cancelPendingFollowUp()
        }
    }
    
    private func refreshEnabledSensors(from sensors: [Sensor_p]?) {
        guard let sensors else { return }
        var enabledKeys = Set<String>()
        var enabledFans = Set<String>()
        for s in sensors where s.state {
            enabledKeys.insert(s.key)
            if s is Fan {
                enabledFans.insert(s.key)
            }
        }
        self.stateLock.lock()
        self._enabledSensorKeys = enabledKeys
        self._enabledFanKeys = enabledFans
        self.stateLock.unlock()
    }
    
    private func updateEnabledSensor(key: String, enabled: Bool) {
        let isFan = self.sensorsReader?.list.sensors.first(where: { $0.key == key }) is Fan
        self.stateLock.lock()
        if enabled {
            self._enabledSensorKeys.insert(key)
            if isFan {
                self._enabledFanKeys.insert(key)
            }
        } else {
            self._enabledSensorKeys.remove(key)
            self._enabledFanKeys.remove(key)
        }
        self.stateLock.unlock()
    }
    
    public override func willTerminate() {
        guard SMCHelper.shared.isActive(), let reader = self.sensorsReader else { return }
        
        reader.list.sensors.filter({ $0 is Fan }).forEach { (s: Sensor_p) in
            if let f = s as? Fan, let mode = f.customMode {
                if !mode.isAutomatic {
                    SMCHelper.shared.setFanMode(f.id, mode: FanMode.automatic.rawValue)
                }
            }
        }
    }
    
    private func usageCallback(_ raw: Sensors_List?) {
        guard let value = raw, self.enabled else { return }
        
        let sensors = value.sensors
        let polledKeys: Set<String>? = self.sensorsReader == nil ? Set<String>() : self.sensorsReader?.lastPolledKeys
        
        self.stateLock.lock()
        let selectedSensor = self._selectedSensor
        let fanValueState = self._fanValueState
        let enabledKeys = self._enabledSensorKeys
        let enabledFanKeys = self._enabledFanKeys
        let popup = self.popupView
        let portal = self.portalView
        let notifications = self.notificationsView
        self.stateLock.unlock()
        
        popup?.usageCallback(sensors, polledKeys: polledKeys)
        portal?.usageCallback(sensors)
        notifications?.usageCallback(sensors)
        
        let activeWidgets = self.menuBar.widgets.filter { $0.isActive }
        self.sensorsReader?.sleepMode(state: activeWidgets.count == 1 && activeWidgets[0].type == .label)
        
        let useCachedEnabled = (self.sensorsReader != nil)
        let tempUnit = UnitTemperature.current
        
        activeWidgets.forEach { (w: SWidget) in
            switch w.item {
            case let widget as Mini:
                if let active = sensors.first(where: { $0.key == selectedSensor }) {
                    var value: Double
                    if let sensor = active as? Sensor {
                        let local = sensor.localValue(in: tempUnit)
                        value = (sensor.type == .temperature ? local.rounded(.toNearestOrEven) : local) / 100
                    } else {
                        value = active.localValue / 100
                    }
                    var unit: String = active.miniUnit
                    if let fan = active as? Fan, fanValueState == .percentage {
                        value = Double(fan.percentage) / 100
                        unit = "%"
                    }
                    if value > 999 {
                        unit = ""
                    }
                    widget.setValue(value)
                    widget.setSuffix(unit)
                }
            case let widget as StackWidget:
                var list: [Stack_t] = []
                if !useCachedEnabled || !enabledKeys.isEmpty {
                    for s in sensors {
                        let isEnabled = useCachedEnabled ? enabledKeys.contains(s.key) : (s.group != .unknown && s.state)
                        guard isEnabled else { continue }
                        let formatted: String
                        if let f = s as? Fan {
                            formatted = fanValueState == .percentage ? "\(f.percentage)%" : f.formattedMiniValue
                        } else if let sensor = s as? Sensor {
                            formatted = sensor.formattedMiniValue(in: tempUnit)
                        } else {
                            formatted = s.formattedMiniValue
                        }
                        list.append(Stack_t(key: s.key, value: formatted))
                    }
                }
                widget.setValues(list)
            case let widget as BarChart:
                var flatList: [[ColorValue]] = []
                if !useCachedEnabled || !enabledFanKeys.isEmpty {
                    for s in sensors {
                        guard let f = s as? Fan else { continue }
                        let isEnabled = useCachedEnabled ? enabledFanKeys.contains(f.key) : f.state
                        if isEnabled {
                            flatList.append([ColorValue(Double(f.percentage) / 100)])
                        }
                    }
                }
                widget.setValue(flatList)
            case let widget as IconWidget:
                widget.setValue(sensors.contains(where: { $0 is Fan && !$0.isComputed && $0.value > 0 }))
            default: break
            }
        }
    }
}
