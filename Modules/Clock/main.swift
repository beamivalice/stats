//
//  main.swift
//  Clock
//
//  Created by Serhiy Mytrovtsiy on 23/03/2023
//  Using Swift 5.0
//  Running on macOS 13.2
//
//  Copyright © 2023 Serhiy Mytrovtsiy. All rights reserved.
//

import Foundation
import Kit

public struct Clock_t: Codable {
    public var id: String = UUID().uuidString
    public var enabled: Bool = true
    
    public var name: String
    public var format: String
    public var tz: String
    public var calendar: String
    
    public var value: Date? = nil
    
    private enum CodingKeys: String, CodingKey {
        case id, enabled, name, format, tz, calendar, value
    }
    
    public init(id: String = UUID().uuidString, enabled: Bool = true, name: String, format: String, tz: String, calendar: String = "gregorian", value: Date? = nil) {
        self.id = id
        self.enabled = enabled
        self.name = name
        self.format = format
        self.tz = tz
        self.calendar = calendar
        self.value = value
    }
    
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        
        self.id = try container.decodeIfPresent(String.self, forKey: .id) ?? UUID().uuidString
        self.enabled = try container.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
        self.name = try container.decode(String.self, forKey: .name)
        self.format = try container.decode(String.self, forKey: .format)
        self.tz = try container.decode(String.self, forKey: .tz)
        self.calendar = try container.decodeIfPresent(String.self, forKey: .calendar) ?? Clock.defaultCalendar
        self.value = try container.decodeIfPresent(Date.self, forKey: .value)
    }
    
    var popupIndex: Int {
        get { Store.shared.int(key: "clock_\(self.id)_popupIndex", defaultValue: -1) }
        set { Store.shared.set(key: "clock_\(self.id)_popupIndex", value: newValue) }
    }
    var popupState: Bool {
        get { Store.shared.bool(key: "clock_\(self.id)_popupState", defaultValue: true) }
        set { Store.shared.set(key: "clock_\(self.id)_popupState", value: newValue) }
    }
    
    public func formatted() -> String {
        Clock_t.formatter(format: self.format, tz: self.tz, calendarKey: self.calendar).string(from: self.value ?? Date())
    }
    
    private static let formattersQueue = DispatchQueue(label: "eu.exelban.Stats.Clock.formatters")
    private static var formatters: [String: DateFormatter] = [:]
    
    private static func formatter(format: String, tz: String, calendarKey: String) -> DateFormatter {
        let timeZone = TimeZone(from: tz)
        let key = "\(calendarKey)|\(timeZone.identifier)|\(format)"
        
        return Clock_t.formattersQueue.sync {
            if let formatter = Clock_t.formatters[key] {
                return formatter
            }
            
            let formatter = DateFormatter()
            var calendar = Clock.calendar(from: calendarKey)
            calendar.timeZone = timeZone
            formatter.calendar = calendar
            formatter.dateFormat = format
            formatter.timeZone = timeZone
            Clock_t.formatters[key] = formatter
            return formatter
        }
    }
}

public class Clock: Module {
    private var popupView: Popup? = nil
    private var portalView: Portal? = nil
    private var settingsView: Settings? = nil
    
    private var reader: ClockReader?
    
    static var list: [Clock_t] {
        guard let objects = Store.shared.data(key: "\(ModuleType.clock.stringValue)_list") else {
            return [Clock.local]
        }
        
        return Clock.listQueue.sync {
            if let cached = Clock.cachedList, cached.raw == objects {
                return cached.list
            }
            
            let decoder = JSONDecoder()
            guard let objectsDecoded = try? decoder.decode(Array.self, from: objects) as [Clock_t] else {
                return [Clock.local]
            }
            Clock.cachedList = (objects, objectsDecoded)
            return objectsDecoded
        }
    }
    private static let listQueue = DispatchQueue(label: "eu.exelban.Stats.Clock.list")
    private static var cachedList: (raw: Data, list: [Clock_t])? = nil
    
    public override var supportsPortal: Bool { true }
    
    public init() {
        super.init(moduleType: .clock)
    }
    
    public override func makePopup() -> Popup_p? { self.ensurePopupView() }
    public override func makeSettings() -> Settings_v? { self.ensureSettingsView() }
    public override func makePortal() -> Portal_p? { self.ensurePortalView() }
    
    private func currentClocks() -> [Clock_t] {
        let now = self.reader?.value ?? Date()
        var clocks = Clock.list
        for i in clocks.indices {
            clocks[i].value = now
        }
        return clocks
    }
    
    private func ensurePopupView() -> Popup {
        if let view = self.popupView { return view }
        let view = Popup(.clock)
        view.callback(self.currentClocks())
        self.popupView = view
        return view
    }
    
    private func ensureSettingsView() -> Settings {
        if let view = self.settingsView { return view }
        let view = Settings(.clock)
        view.callback = { [weak self] in
            guard let self, self.enabled, let reader = self.reader else { return }
            reader.stop()
            reader.start()
        }
        self.settingsView = view
        return view
    }
    
    private func ensurePortalView() -> Portal {
        if let view = self.portalView { return view }
        let view = Portal(.clock, height: 110)
        view.ensureLoaded()
        view.callback(self.currentClocks())
        self.portalView = view
        return view
    }
    
    public override func setupReaders() {
        self.reader = ClockReader(.clock) { [weak self] value in
            self?.callback(value)
        }
        self.setReaders([self.reader])
    }
    
    private func callback(_ value: Date?) {
        guard let value else { return }
        
        var clocks: [Clock_t] = Clock.list
        var widgetList: [Stack_t] = []
        
        for (i, c) in clocks.enumerated() {
            clocks[i].value = value
            if c.enabled {
                widgetList.append(Stack_t(key: c.name, value: clocks[i].formatted()))
            }
        }
        
        if self.popupView != nil || self.portalView != nil {
            DispatchQueue.main.async(execute: {
                self.popupView?.callback(clocks)
                self.portalView?.callback(clocks)
            })
        }
        
        self.menuBar.widgets.filter{ $0.isActive }.forEach { (w: SWidget) in
            switch w.item {
            case let widget as StackWidget: widget.setValues(widgetList)
            default: break
            }
        }
    }
}

extension Clock {
    static let defaultCalendar = "gregorian"
    static let localID: String = UUID().uuidString
    static var local: Clock_t {
        Clock_t(id: Clock.localID, name: localizedString("Local time"), format: "yyyy-MM-dd HH:mm:ss", tz: "local")
    }
    static func calendar(from key: String) -> Calendar {
        if let calendar = NSCalendar(calendarIdentifier: NSCalendar.Identifier(key)) {
            return calendar as Calendar
        }
        return Calendar(identifier: .gregorian)
    }
    static var calendarIdentifiers: [String] {
        var identifiers = [
            "gregorian",
            "buddhist",
            "chinese",
            "coptic",
            "ethiopic",
            "ethioaa",
            "hebrew",
            "iso8601",
            "indian",
            "islamic",
            "islamic-civil",
            "japanese",
            "persian",
            "roc",
            "islamic-tbla",
            "islamic-umalqura"
        ]
        
        if #available(macOS 26.0, *) {
            identifiers.append(contentsOf: [
                "bangla",
                "gujarati",
                "kannada",
                "malayalam",
                "marathi",
                "odia",
                "tamil",
                "telugu",
                "vikram",
                "dangi",
                "vietnamese"
            ])
        }
        
        return identifiers.filter { NSCalendar(calendarIdentifier: NSCalendar.Identifier($0)) != nil }
    }
    static var calendars: [KeyValue_t] {
        self.calendarIdentifiers.map {
            KeyValue_t(key: $0, value: (NSLocale.current as NSLocale).localizedString(forCalendarIdentifier: $0) ?? $0)
        }
    }
    static var zones: [KeyValue_t] {
        [
            KeyValue_t(key: "local", value: "Local"),
            KeyValue_t(key: "separator", value: "separator"),
            KeyValue_t(key: "-12", value: "UTC-12:00"),
            KeyValue_t(key: "-11", value: "UTC-11:00"),
            KeyValue_t(key: "-10", value: "UTC-10:00"),
            KeyValue_t(key: "-9", value: "UTC-9:00"),
            KeyValue_t(key: "-8", value: "UTC-8:00"),
            KeyValue_t(key: "-7", value: "UTC-7:00"),
            KeyValue_t(key: "-6", value: "UTC-6:00"),
            KeyValue_t(key: "-5", value: "UTC-5:00"),
            KeyValue_t(key: "-4:30", value: "UTC-4:30"),
            KeyValue_t(key: "-4", value: "UTC-4:00"),
            KeyValue_t(key: "-3:30", value: "UTC-3:30"),
            KeyValue_t(key: "-3", value: "UTC-3:00"),
            KeyValue_t(key: "-2", value: "UTC-2:00"),
            KeyValue_t(key: "-1", value: "UTC-1:00"),
            KeyValue_t(key: "0", value: "UTC"),
            KeyValue_t(key: "1", value: "UTC+1:00"),
            KeyValue_t(key: "2", value: "UTC+2:00"),
            KeyValue_t(key: "3", value: "UTC+3:00"),
            KeyValue_t(key: "3:30", value: "UTC+3:30"),
            KeyValue_t(key: "4", value: "UTC+4:00"),
            KeyValue_t(key: "4:30", value: "UTC+4:30"),
            KeyValue_t(key: "5", value: "UTC+5:00"),
            KeyValue_t(key: "5:30", value: "UTC+5:30"),
            KeyValue_t(key: "5:45", value: "UTC+5:45"),
            KeyValue_t(key: "6", value: "UTC+6:00"),
            KeyValue_t(key: "6:30", value: "UTC+6:30"),
            KeyValue_t(key: "7", value: "UTC+7:00"),
            KeyValue_t(key: "8", value: "UTC+8:00"),
            KeyValue_t(key: "9", value: "UTC+9:00"),
            KeyValue_t(key: "9:30", value: "UTC+9:30"),
            KeyValue_t(key: "10", value: "UTC+10:00"),
            KeyValue_t(key: "10:30", value: "UTC+10:30"),
            KeyValue_t(key: "11", value: "UTC+11:00"),
            KeyValue_t(key: "12", value: "UTC+12:00"),
            KeyValue_t(key: "13", value: "UTC+13:00"),
            KeyValue_t(key: "14", value: "UTC+14:00"),
            KeyValue_t(key: "separator", value: "separator")
        ] + TimeZone.knownTimeZoneIdentifiers.map { KeyValue_t(key: $0, value: $0) }
    }
}
