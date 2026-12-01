//
//  main.swift
//  Bluetooth
//
//  Created by Serhiy Mytrovtsiy on 08/06/2021.
//  Using Swift 5.0.
//  Running on macOS 10.15.
//
//  Copyright © 2021 Serhiy Mytrovtsiy. All rights reserved.
//

import Foundation
import Kit
import CoreBluetooth

public struct BLEDevice: Codable {
    let address: String
    var name: String
    var uuid: UUID?
    
    var RSSI: Int? = nil
    var batteryLevel: [KeyValue_t] = []
    
    var isConnected: Bool = false
    var isPaired: Bool = false
    
    var vendorId: Int? = nil
    var productId: Int? = nil
    
    var peripheral: CBPeripheral? = nil
    var isPeripheralInitialized: Bool = false
    
    var id: String {
        get { self.uuid?.uuidString ?? self.address }
    }
    
    var state: Bool {
        get { Store.shared.bool(key: "ble_\(self.id)", defaultValue: false) }
    }
    var notificationThreshold: String {
        Store.shared.string(key: "ble_\(self.id)_notification", defaultValue: "")
    }
    
    private enum CodingKeys: String, CodingKey {
        case address, name, uuid, RSSI, batteryLevel, isConnected, isPaired, vendorId, productId
    }
    
    init(address: String, name: String, uuid: UUID?, RSSI: Int?, batteryLevel: [KeyValue_t], isConnected: Bool, isPaired: Bool, vendorId: Int? = nil, productId: Int? = nil) {
        self.address = address
        self.name = name
        self.uuid = uuid
        self.RSSI = RSSI
        self.batteryLevel = batteryLevel
        self.isConnected = isConnected
        self.isPaired = isPaired
        self.vendorId = vendorId
        self.productId = productId
    }
    
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.address = try container.decode(String.self, forKey: .address)
        self.name = try container.decode(String.self, forKey: .name)
        self.uuid = try? container.decode(UUID.self, forKey: .uuid)
        self.RSSI = try? container.decode(Int.self, forKey: .RSSI)
        self.batteryLevel = try container.decode(Array<KeyValue_t>.self, forKey: .batteryLevel)
        self.isConnected = try container.decode(Bool.self, forKey: .isConnected)
        self.isPaired = try container.decode(Bool.self, forKey: .isPaired)
        self.vendorId = try? container.decode(Int.self, forKey: .vendorId)
        self.productId = try? container.decode(Int.self, forKey: .productId)
    }
    
    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(self.address, forKey: .address)
        try container.encode(self.name, forKey: .name)
        try container.encode(self.uuid, forKey: .uuid)
        try container.encode(self.RSSI, forKey: .RSSI)
        try container.encode(self.batteryLevel, forKey: .batteryLevel)
        try container.encode(self.isConnected, forKey: .isConnected)
        try container.encode(self.isPaired, forKey: .isPaired)
        try container.encode(self.vendorId, forKey: .vendorId)
        try container.encode(self.productId, forKey: .productId)
    }
}

public class Bluetooth: Module {
    private var devicesReader: DevicesReader?
    private var popupView: Popup? = nil
    private var settingsView: Settings? = nil
    private var notificationsView: Notifications? = nil
    private var latestActive: [BLEDevice] = []
    
    public init() {
        super.init(moduleType: .bluetooth)
    }
    
    public override func makePopup() -> Popup_p? { self.ensurePopupView() }
    public override func makeSettings() -> Settings_v? { self.ensureSettingsView() }
    public override func makeNotifications() -> NotificationsWrapper? { self.ensureNotificationsView() }
    
    private func ensurePopupView() -> Popup {
        if let view = self.popupView { return view }
        let view = Popup()
        if !self.latestActive.isEmpty {
            view.batteryCallback(self.latestActive)
        }
        self.popupView = view
        return view
    }
    
    private func ensureSettingsView() -> Settings {
        if let view = self.settingsView { return view }
        let view = Settings()
        view.callback = { [weak self] in
            self?.devicesReader?.read()
        }
        if !self.latestActive.isEmpty {
            view.setList(self.latestActive)
        }
        self.settingsView = view
        return view
    }
    
    private func ensureNotificationsView() -> Notifications {
        if let view = self.notificationsView { return view }
        let view = Notifications(.bluetooth)
        if !self.latestActive.isEmpty {
            view.callback(self.latestActive)
        }
        self.notificationsView = view
        return view
    }
    
    public override func setupReaders() {
        self.devicesReader = DevicesReader { [weak self] value in
            self?.batteryCallback(value)
        }
        self.setReaders([self.devicesReader])
    }
    
    private func batteryCallback(_ raw: [BLEDevice]?) {
        guard let value = raw, self.enabled else { return }
        
        let active = value.filter{ $0.isPaired || ($0.isConnected && !$0.batteryLevel.isEmpty) }
        self.latestActive = active
        self.popupView?.batteryCallback(active)
        if self.settingsView != nil || self.notificationsView != nil || active.contains(where: { !$0.notificationThreshold.isEmpty }) {
            DispatchQueue.main.async(execute: {
                self.settingsView?.setList(active)
                if self.notificationsView != nil || active.contains(where: { !$0.notificationThreshold.isEmpty }) {
                    self.ensureNotificationsView().callback(active)
                }
            })
        }
        
        var list: [Stack_t] = []
        active.forEach { (d: BLEDevice) in
            if d.state {
                d.batteryLevel.forEach { (p: KeyValue_t) in
                    list.append(Stack_t(key: "\(d.address)-\(p.key)", value: "\(p.value)%", label: d.name))
                }
            }
        }
        
        self.menuBar.widgets.filter{ $0.isActive }.forEach { (w: SWidget) in
            switch w.item {
            case let widget as StackWidget: widget.setValues(list)
            default: break
            }
        }
    }
}
