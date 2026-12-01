//
//  portal.swift
//  Sensors
//
//  Created by Serhiy Mytrovtsiy on 14/01/2024
//  Using Swift 5.0
//  Running on macOS 14.3
//
//  Copyright © 2024 Serhiy Mytrovtsiy. All rights reserved.
//

import AppKit
import Kit

public class Portal: PortalWrapper {
    private var container: ScrollableStackView = ScrollableStackView()
    
    private var list: [String: ValueSensorView] = [:]
    private var sensors: [Sensor_p] = []
    
    private let stateLock = NSLock()
    private var _isVisible: Bool = false
    private var latestValues: [Sensor_p]? = nil
    private weak var observedWindow: NSWindow? = nil
    
    public var isVisible: Bool {
        self.stateLock.lock()
        defer { self.stateLock.unlock() }
        return self._isVisible
    }
    public var onVisibilityChange: ((Bool) -> Void)? = nil
    
    private var unknownSensorsState: Bool {
        Store.shared.bool(key: "Sensors_unknown", defaultValue: false)
    }
    private var fanValueState: FanValue {
        FanValue(rawValue: Store.shared.string(key: "Sensors_popup_fanValue", defaultValue: FanValue.percentage.rawValue)) ?? .percentage
    }
    
    deinit {
        NotificationCenter.default.removeObserver(self)
    }
    
    public override func load() {
        self.container.stackView.spacing = 0
        self.body.addArrangedSubview(self.container)
    }
    
    public override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        
        if let oldWindow = self.observedWindow {
            NotificationCenter.default.removeObserver(self, name: NSWindow.didChangeOcclusionStateNotification, object: oldWindow)
            NotificationCenter.default.removeObserver(self, name: NSWindow.willCloseNotification, object: oldWindow)
            self.observedWindow = nil
        }
        NotificationCenter.default.removeObserver(self, name: .popupVisibilityChanged, object: nil)
        
        if let window = self.window {
            self.observedWindow = window
            NotificationCenter.default.addObserver(self, selector: #selector(self.windowOcclusionChanged), name: NSWindow.didChangeOcclusionStateNotification, object: window)
            NotificationCenter.default.addObserver(self, selector: #selector(self.windowWillClose), name: NSWindow.willCloseNotification, object: window)
            NotificationCenter.default.addObserver(self, selector: #selector(self.popupVisibilityChanged), name: .popupVisibilityChanged, object: nil)
            if self.list.isEmpty && !self.sensors.isEmpty {
                self.buildRows()
            }
        } else {
            self.unloadRows()
        }
        
        self.refreshVisibility()
    }
    
    @objc private func windowOcclusionChanged() {
        self.refreshVisibility()
    }
    
    @objc private func windowWillClose() {
        self.refreshVisibility(forceHidden: true)
    }
    
    @objc private func popupVisibilityChanged() {
        DispatchQueue.main.async { [weak self] in
            self?.refreshVisibility()
        }
    }
    
    private func refreshVisibility(forceHidden: Bool = false) {
        let visible = !forceHidden && (self.window.map { $0.isVisible && $0.occlusionState.contains(.visible) } ?? false)
        
        self.stateLock.lock()
        let changed = self._isVisible != visible
        self._isVisible = visible
        let cached = visible ? self.latestValues : nil
        self.stateLock.unlock()
        
        if visible {
            if self.list.isEmpty && !self.sensors.isEmpty {
                self.buildRows()
            }
            if let cached {
                self.render(cached)
            }
        }
        if changed {
            self.onVisibilityChange?(visible)
        }
    }
    
    private func unloadRows() {
        guard !self.list.isEmpty else { return }
        self.container.stackView.subviews.forEach { $0.removeFromSuperview() }
        self.list.removeAll()
    }
    
    private func buildRows() {
        var list = self.sensors.filter { $0.popupState }
        if !self.unknownSensorsState {
            list = list.filter { $0.group != .unknown }
        }
        
        self.unloadRows()
        
        let width: CGFloat = Constants.Popup.width - self.body.edgeInsets.left - self.body.edgeInsets.right
        let fanValue = self.fanValueState
        list.forEach { s in
            let v = ValueSensorView(s, width: width, toggleable: false, callback: {})
            v.update(self.formattedValue(s, fanValue: fanValue))
            self.container.stackView.addArrangedSubview(v)
            v.widthAnchor.constraint(equalTo: self.container.stackView.widthAnchor).isActive = true
            self.list[s.key] = v
        }
    }
    
    public func setup(_ values: [Sensor_p]? = nil) {
        guard let list = values else { return }
        self.sensors = list
        if self.window != nil {
            self.buildRows()
        } else {
            self.unloadRows()
        }
    }
    
    public func usageCallback(_ values: [Sensor_p]) {
        self.stateLock.lock()
        self.latestValues = values
        let visible = self._isVisible
        self.stateLock.unlock()
        
        guard visible else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self, self.window?.isVisible ?? false else { return }
            self.render(values)
        }
    }
    
    private func render(_ values: [Sensor_p]) {
        let fanValue = self.fanValueState
        for s in values {
            if let v = self.list[s.key] {
                v.update(self.formattedValue(s, fanValue: fanValue))
            }
        }
    }
    
    private func formattedValue(_ sensor: Sensor_p, fanValue: FanValue) -> String {
        if let fan = sensor as? Fan {
            return fanValue == .percentage ? "\(fan.percentage)%" : fan.formattedValue
        }
        return sensor.formattedPopupValue
    }
}
