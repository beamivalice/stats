//
//  readers.swift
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

internal enum SensorPollScope {
    case all
    case selective(keys: Set<String>, includeAllFans: Bool)
}

private struct SensorIndex {
    var byKey: [String: Int] = [:]
    var cpuTempIndices: [Int] = []
    var gpuTempIndices: [Int] = []
    var hidCpuTempIndices: [Int] = []
    var hidGpuTempIndices: [Int] = []
    var hidSocTempIndices: [Int] = []
    var fanIndices: [Int] = []
    var hidTempByKey: [String: Int] = [:]
    var hidVoltByKey: [String: Int] = [:]
    
    var avgCPU: Int? = nil
    var hotCPU: Int? = nil
    var avgGPU: Int? = nil
    var hotGPU: Int? = nil
    var avgSOC: Int? = nil
    var hotSOC: Int? = nil
    var fastestFan: Int? = nil
    var pstr: Int? = nil
    var totalSystemConsumption: Int? = nil
    var avgSystemTotal: Int? = nil
    var cpuPower: Int? = nil
    var gpuPower: Int? = nil
    var anePower: Int? = nil
    var ramPower: Int? = nil
    var pciPower: Int? = nil
    var vd0r: Int? = nil
    var id0r: Int? = nil
    
    init(_ sensors: [Sensor_p] = []) {
        self.byKey.reserveCapacity(sensors.count)
        for (i, s) in sensors.enumerated() {
            if self.byKey[s.key] == nil {
                self.byKey[s.key] = i
            }
            if s.group == .CPU && s.type == .temperature && s.average {
                self.cpuTempIndices.append(i)
            }
            if s.group == .GPU && s.type == .temperature && s.average {
                self.gpuTempIndices.append(i)
            }
            if s.group == .hid {
                if s.type == .temperature {
                    self.hidTempByKey[s.key] = i
                } else if s.type == .voltage {
                    self.hidVoltByKey[s.key] = i
                }
            }
            if s.key.hasPrefix("pACC MTR Temp") || s.key.hasPrefix("eACC MTR Temp") {
                self.hidCpuTempIndices.append(i)
            } else if s.key.hasPrefix("GPU MTR Temp") {
                self.hidGpuTempIndices.append(i)
            } else if s.key.hasPrefix("SOC MTR Temp") {
                self.hidSocTempIndices.append(i)
            }
            if s.type == .fan && !s.isComputed {
                self.fanIndices.append(i)
            }
            switch s.key {
            case "Average CPU": self.avgCPU = i
            case "Hottest CPU": self.hotCPU = i
            case "Average GPU": self.avgGPU = i
            case "Hottest GPU": self.hotGPU = i
            case "Average SOC": self.avgSOC = i
            case "Hottest SOC": self.hotSOC = i
            case "Fastest fan": self.fastestFan = i
            case "PSTR": self.pstr = i
            case "Total System Consumption": self.totalSystemConsumption = i
            case "Average System Total": self.avgSystemTotal = i
            case "CPU Power": self.cpuPower = i
            case "GPU Power": self.gpuPower = i
            case "ANE Power": self.anePower = i
            case "RAM Power": self.ramPower = i
            case "PCI Power": self.pciPower = i
            case "VD0R": self.vd0r = i
            case "ID0R": self.id0r = i
            default: break
            }
        }
    }
}

internal class SensorsReader: Reader<Sensors_List> {
    static let HIDtypes: [SensorType] = [.temperature, .voltage]
    private static let ioPowerKeys: Set<String> = ["CPU Power", "GPU Power", "ANE Power", "RAM Power", "PCI Power"]
    
    internal var list: Sensors_List = Sensors_List()
    internal var pollScope: () -> SensorPollScope = { .all }
    
    private let readLock = NSLock()
    private let refreshQueue = DispatchQueue(label: "eu.exelban.Stats.Sensors.refresh", qos: .userInitiated)
    private let followUpLock = NSLock()
    private var ioFollowUpWork: DispatchWorkItem? = nil
    
    private let polledKeysLock = NSLock()
    private var _lastPolledKeys: Set<String>? = nil
    internal var lastPolledKeys: Set<String>? {
        self.polledKeysLock.lock()
        defer { self.polledKeysLock.unlock() }
        return self._lastPolledKeys
    }
    
    private var sensorIndex = SensorIndex()
    private var lastRead: TimeInterval = ProcessInfo.processInfo.systemUptime
    private let firstRead: TimeInterval = ProcessInfo.processInfo.systemUptime
    private var lastIOSensorsRead: Date? = nil
    
    private var hidState: Bool
    private var unknownSensorsState: Bool
    
    private var channels: CFMutableDictionary? = nil
    private var subscription: IOReportSubscriptionRef? = nil
    private var ioReportUnavailable: Bool = false
    private var powers: (CPU: Double, GPU: Double, ANE: Double, RAM: Double, PCI: Double) = (0.0, 0.0, 0.0, 0.0, 0.0)
    
    init(callback: @escaping (T?) -> Void = {_ in }) {
        self.hidState = Store.shared.bool(key: "Sensors_hid", defaultValue: false)
        self.unknownSensorsState = Store.shared.bool(key: "Sensors_unknown", defaultValue: false)
        super.init(.sensors, callback: callback)
        
        let sensors = self.sensors()
        self.updateSensorList { _ in sensors }
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(self.handleWake), name: NSWorkspace.didWakeNotification, object: nil)
    }
    
    deinit {
        self.cancelPendingFollowUp()
        NSWorkspace.shared.notificationCenter.removeObserver(self)
        AppleSiliconSensorsReset()
    }
    
    public override func setup() {
        self.defaultInterval = 3
    }
    
    public override func stop() {
        self.cancelPendingFollowUp()
        super.stop()
        self.resetHIDSensors()
    }
    
    public override func terminate() {
        self.cancelPendingFollowUp()
        self.resetHIDSensors()
    }
    
    @objc private func handleWake() {
        self.resetHIDSensors()
        self.readLock.lock()
        self.lastIOSensorsRead = nil
        self.readLock.unlock()
    }
    
    private func resetHIDSensors() {
        AppleSiliconSensorsReset()
    }
    
    internal func refreshAsync() {
        self.refreshQueue.async { [weak self] in
            self?.read()
        }
    }
    
    internal func cancelPendingFollowUp() {
        self.followUpLock.lock()
        self.ioFollowUpWork?.cancel()
        self.ioFollowUpWork = nil
        self.followUpLock.unlock()
    }
    
    private func scheduleIOFollowUp() {
        self.followUpLock.lock()
        self.ioFollowUpWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.followUpLock.lock()
            self.ioFollowUpWork = nil
            self.followUpLock.unlock()
            
            switch self.pollScope() {
            case .all:
                self.read()
            case .selective(let keys, _):
                if !Self.ioPowerKeys.isDisjoint(with: keys) {
                    self.read()
                }
            }
        }
        self.ioFollowUpWork = work
        self.followUpLock.unlock()
        self.refreshQueue.asyncAfter(deadline: .now() + 0.25, execute: work)
    }
    
    private func updateSensorList(_ transform: ([Sensor_p]) -> [Sensor_p]) {
        self.list.update { current in
            let sensors = transform(current)
            self.sensorIndex = SensorIndex(sensors)
            var names: [String: String] = [:]
            for sensor in sensors where sensor.group != .unknown && names[sensor.key] == nil {
                names[sensor.key] = sensor.name
            }
            SystemStats.shared.setSensorNames(names)
            return sensors
        }
    }
    
    private static func sensorType(forSMCKey key: String) -> SensorType? {
        switch key.prefix(1) {
        case "T": return .temperature
        case "V": return .voltage
        case "P": return .power
        case "I": return .current
        default: return nil
        }
    }
    
    private func knownSMCSensorKeys() -> Set<String> {
        var keys = Set<String>()
        var sensorsList = SensorsList
        if let platform = SystemKit.shared.device.platform {
            sensorsList = sensorsList.filter({ $0.platforms.contains(platform) })
        }
        for s in sensorsList {
            if s.key.contains("%") {
                for i in 0..<10 {
                    keys.insert(s.key.replacingOccurrences(of: "%", with: "\(i)"))
                }
            } else {
                keys.insert(s.key)
            }
        }
        return keys
    }
    
    private func sensors() -> [Sensor_p] {
        let allKeys = SMC.shared.getAllKeys().filter { key in
            Self.sensorType(forSMCKey: key) != nil
        }
        var availableSet = Set(allKeys)
        var list: [Sensor_p] = []
        var sensorsList = SensorsList
        
        if let platform = SystemKit.shared.device.platform {
            sensorsList = sensorsList.filter({ $0.platforms.contains(platform) })
        }
        
        if let count = SMC.shared.getValue("FNum") {
            list += self.loadFans(Int(count))
        }
        
        for s in sensorsList where !s.key.contains("%") {
            if availableSet.remove(s.key) != nil {
                list.append(s)
            }
        }
        for s in sensorsList where s.key.contains("%") {
            var index = 1
            for i in 0..<10 {
                let key = s.key.replacingOccurrences(of: "%", with: "\(i)")
                if availableSet.remove(key) != nil {
                    var sensor = s.copy()
                    sensor.key = key
                    sensor.name = s.name.replacingOccurrences(of: "%", with: "\(index)")
                    list.append(sensor)
                    index += 1
                }
            }
        }
        
        if self.unknownSensorsState {
            for key in allKeys where availableSet.contains(key) {
                if let t = Self.sensorType(forSMCKey: key) {
                    list.append(Sensor(key: key, name: key, group: .unknown, type: t, platforms: []))
                }
            }
        }
        
        for i in list.indices where list[i].type != .fan {
            if let newValue = SMC.shared.getValue(list[i].key) {
                list[i].value = newValue
            }
        }
        
        var results: [Sensor_p] = list.filter { s in
            if s.type == .temperature && (s.value == 0 || s.value > 110) {
                return false
            } else if s.type == .current && s.value > 100 {
                return false
            }
            return true
        }
        
        #if arch(arm64)
        if self.hidState {
            results += self.initHIDSensors()
        }
        results += self.initIOSensors()
        #endif
        results += self.initCalculatedSensors(results)
        
        return results
    }
    
    private func loadUnknownSensors(excluding existingKeys: Set<String>) -> [Sensor_p] {
        let knownKeys = self.knownSMCSensorKeys()
        let allKeys = SMC.shared.getAllKeys()
        var list: [Sensor_p] = []
        
        for key in allKeys {
            guard !existingKeys.contains(key), !knownKeys.contains(key),
                  let type = Self.sensorType(forSMCKey: key) else {
                continue
            }
            var sensor = Sensor(key: key, name: key, group: .unknown, type: type, platforms: [])
            if let newValue = SMC.shared.getValue(key) {
                sensor.value = newValue
            }
            if sensor.type == .temperature && (sensor.value == 0 || sensor.value > 110) {
                continue
            } else if sensor.type == .current && sensor.value > 100 {
                continue
            }
            list.append(sensor)
        }
        
        return list
    }
    
    private func pollSMC(at i: Int, in sensors: inout [Sensor_p]) {
        guard sensors[i].group != .hid && !sensors[i].isComputed else { return }
        if !self.unknownSensorsState && sensors[i].group == .unknown { return }
        
        var newValue = SMC.shared.getValue(sensors[i].key) ?? 0
        if sensors[i].type == .temperature && sensors[i].group == .CPU &&
            (newValue < 10 || newValue > 120) { // fix for m2 broken sensors
            newValue = sensors[i].value
        }
        sensors[i].value = newValue
    }
    
    public override func read() {
        let scope = self.pollScope()
        #if arch(arm64)
        var needsFollowUp = false
        #endif
        
        self.readLock.lock()
        var sensors = self.list.sensors
        let index = self.sensorIndex
        
        let pollAll: Bool
        let requestedKeys: Set<String>
        let includeAllFans: Bool
        switch scope {
        case .all:
            pollAll = true
            requestedKeys = []
            includeAllFans = true
        case .selective(let keys, let allFans):
            pollAll = false
            requestedKeys = keys
            includeAllFans = allFans
        }
        
        let needCPUCalc = pollAll || requestedKeys.contains("Average CPU") || requestedKeys.contains("Hottest CPU")
        let needGPUCalc = pollAll || requestedKeys.contains("Average GPU") || requestedKeys.contains("Hottest GPU")
        let needFastestFan = pollAll || requestedKeys.contains("Fastest fan")
        let needPowerCalc = pollAll || requestedKeys.contains("Total System Consumption") || requestedKeys.contains("Average System Total")
        
        var polledKeys: Set<String>? = pollAll ? nil : Set<String>()
        var smcIndices = Set<Int>()
        
        if pollAll {
            for i in sensors.indices {
                self.pollSMC(at: i, in: &sensors)
            }
        } else {
            for key in requestedKeys {
                if let idx = index.byKey[key] {
                    smcIndices.insert(idx)
                }
            }
            if needCPUCalc {
                smcIndices.formUnion(index.cpuTempIndices)
            }
            if needGPUCalc {
                smcIndices.formUnion(index.gpuTempIndices)
            }
            if needFastestFan || includeAllFans {
                smcIndices.formUnion(index.fanIndices)
            }
            if needPowerCalc, let pstrIdx = index.pstr {
                smcIndices.insert(pstrIdx)
            }
            for i in smcIndices {
                guard sensors[i].group != .hid && !sensors[i].isComputed else { continue }
                if !self.unknownSensorsState && sensors[i].group == .unknown { continue }
                self.pollSMC(at: i, in: &sensors)
                polledKeys?.insert(sensors[i].key)
            }
        }
        
        #if arch(arm64)
        if self.hidState {
            let needSOCCalc = pollAll || requestedKeys.contains("Average SOC") || requestedKeys.contains("Hottest SOC")
            let needHIDTemp = pollAll || needCPUCalc || needGPUCalc || needSOCCalc ||
                requestedKeys.contains(where: { index.hidTempByKey[$0] != nil })
            let needHIDVolt = pollAll ||
                requestedKeys.contains(where: { index.hidVoltByKey[$0] != nil })
            
            if needHIDTemp {
                let (page, usage, type) = self.m1Preset(type: .temperature)
                AppleSiliconSensors(page, usage, type)?.forEach { (key, value) in
                    guard let key = key as? String, let value = value as? Double, value < 300 && value >= 0 else {
                        return
                    }
                    if let idx = index.hidTempByKey[key] {
                        sensors[idx].value = value
                        polledKeys?.insert(key)
                    }
                }
            }
            if needHIDVolt {
                let (page, usage, type) = self.m1Preset(type: .voltage)
                AppleSiliconSensors(page, usage, type)?.forEach { (key, value) in
                    guard let key = key as? String, let value = value as? Double, value < 300 && value >= 0 else {
                        return
                    }
                    if let idx = index.hidVoltByKey[key] {
                        sensors[idx].value = value
                        polledKeys?.insert(key)
                    }
                }
            }
            
            if needSOCCalc && !index.hidSocTempIndices.isEmpty {
                var sum: Double = 0
                var maxVal = -Double.greatestFiniteMagnitude
                for i in index.hidSocTempIndices {
                    let v = sensors[i].value
                    sum += v
                    if v > maxVal { maxVal = v }
                }
                if let idx = index.avgSOC {
                    sensors[idx].value = sum / Double(index.hidSocTempIndices.count)
                    polledKeys?.insert(sensors[idx].key)
                }
                if let idx = index.hotSOC {
                    sensors[idx].value = maxVal
                    polledKeys?.insert(sensors[idx].key)
                }
            }
        }
        
        let needIOPower = pollAll || !Self.ioPowerKeys.isDisjoint(with: requestedKeys)
        if needIOPower {
            let wasBaseline = (self.lastIOSensorsRead == nil)
            if let (cpu, gpu, ane, ram, pci) = self.IOSensors() {
                if let idx = index.cpuPower {
                    sensors[idx].value = cpu
                    polledKeys?.insert(sensors[idx].key)
                }
                if let idx = index.gpuPower {
                    sensors[idx].value = gpu
                    polledKeys?.insert(sensors[idx].key)
                }
                if let idx = index.anePower {
                    sensors[idx].value = ane
                    polledKeys?.insert(sensors[idx].key)
                }
                if let idx = index.ramPower {
                    sensors[idx].value = ram
                    polledKeys?.insert(sensors[idx].key)
                }
                if let idx = index.pciPower {
                    sensors[idx].value = pci
                    polledKeys?.insert(sensors[idx].key)
                }
            } else if wasBaseline && self.lastIOSensorsRead != nil {
                needsFollowUp = true
            }
        } else if self.lastIOSensorsRead != nil {
            self.lastIOSensorsRead = nil
            self.cancelPendingFollowUp()
        }
        #endif
        
        if needCPUCalc {
            var sum: Double = 0
            var count = 0
            var maxVal = -Double.greatestFiniteMagnitude
            for i in index.cpuTempIndices {
                let v = sensors[i].value
                sum += v
                count += 1
                if v > maxVal { maxVal = v }
            }
            #if arch(arm64)
            if self.hidState {
                for i in index.hidCpuTempIndices {
                    let v = sensors[i].value
                    sum += v
                    count += 1
                    if v > maxVal { maxVal = v }
                }
            }
            #endif
            if count > 0 {
                if let idx = index.avgCPU {
                    sensors[idx].value = sum / Double(count)
                    polledKeys?.insert(sensors[idx].key)
                }
                if let idx = index.hotCPU {
                    sensors[idx].value = maxVal
                    polledKeys?.insert(sensors[idx].key)
                }
            }
        }
        
        if needGPUCalc {
            var sum: Double = 0
            var count = 0
            var maxVal = -Double.greatestFiniteMagnitude
            for i in index.gpuTempIndices {
                let v = sensors[i].value
                sum += v
                count += 1
                if v > maxVal { maxVal = v }
            }
            #if arch(arm64)
            if self.hidState {
                for i in index.hidGpuTempIndices {
                    let v = sensors[i].value
                    sum += v
                    count += 1
                    if v > maxVal { maxVal = v }
                }
            }
            #endif
            if count > 0 {
                if let idx = index.avgGPU {
                    sensors[idx].value = sum / Double(count)
                    polledKeys?.insert(sensors[idx].key)
                }
                if let idx = index.hotGPU {
                    sensors[idx].value = maxVal
                    polledKeys?.insert(sensors[idx].key)
                }
            }
        }
        
        if needFastestFan && index.fanIndices.count > 1, let fastestIdx = index.fastestFan {
            var fastest: Fan? = nil
            for i in index.fanIndices {
                if let f = sensors[i] as? Fan {
                    if fastest == nil || f.value > fastest!.value {
                        fastest = f
                    }
                }
            }
            if let f = fastest, var fan = sensors[fastestIdx] as? Fan {
                fan.value = f.value
                fan.minSpeed = f.minSpeed
                fan.maxSpeed = f.maxSpeed
                sensors[fastestIdx] = fan
                polledKeys?.insert(fan.key)
            }
        }
        
        if let pstrIdx = index.pstr, (pollAll || smcIndices.contains(pstrIdx)), sensors[pstrIdx].value > 0 {
            let now = ProcessInfo.processInfo.systemUptime
            let sinceLastRead = now - self.lastRead
            let sinceFirstRead = now - self.firstRead
            
            if let totalIdx = index.totalSystemConsumption, sinceLastRead > 0 {
                sensors[totalIdx].value += sensors[pstrIdx].value * sinceLastRead / 3600
                polledKeys?.insert(sensors[totalIdx].key)
                if let avgIdx = index.avgSystemTotal, sinceFirstRead > 0 {
                    sensors[avgIdx].value = sensors[totalIdx].value * 3600 / sinceFirstRead
                    polledKeys?.insert(sensors[avgIdx].key)
                }
            }
            
            self.lastRead = now
        }
        
        // cut off low dc in voltage
        if let idx = index.vd0r, (pollAll || smcIndices.contains(idx)), sensors[idx].value < 0.4 {
            sensors[idx].value = 0
        }
        // cut off low dc in current
        if let idx = index.id0r, (pollAll || smcIndices.contains(idx)), sensors[idx].value < 0.05 {
            sensors[idx].value = 0
        }
        
        self.list.update { _ in sensors }
        self.polledKeysLock.lock()
        self._lastPolledKeys = polledKeys
        self.polledKeysLock.unlock()
        self.readLock.unlock()
        
        self.callback(self.list)
        
        #if arch(arm64)
        if needsFollowUp {
            self.scheduleIOFollowUp()
        }
        #endif
    }
    
    private func initCalculatedSensors(_ sensors: [Sensor_p]) -> [Sensor_p] {
        var list: [Sensor_p] = []
        
        var cpuSensors = sensors.filter({ $0.group == .CPU && $0.type == .temperature && $0.average }).map{ $0.value }
        var gpuSensors = sensors.filter({ $0.group == .GPU && $0.type == .temperature && $0.average }).map{ $0.value }
        
        #if arch(arm64)
        if self.hidState {
            cpuSensors += sensors.filter({ $0.key.hasPrefix("pACC MTR Temp") || $0.key.hasPrefix("eACC MTR Temp") }).map{ $0.value }
            gpuSensors += sensors.filter({ $0.key.hasPrefix("GPU MTR Temp") }).map{ $0.value }
        }
        #endif
        
        let fanSensors = sensors.filter({ $0.type == .fan && !$0.isComputed })
        
        if !cpuSensors.isEmpty {
            let value = cpuSensors.reduce(0, +) / Double(cpuSensors.count)
            list.append(Sensor(key: "Average CPU", name: "Average CPU", value: value, group: .CPU, type: .temperature, platforms: Platform.all, isComputed: true))
            if let max = cpuSensors.max() {
                list.append(Sensor(key: "Hottest CPU", name: "Hottest CPU", value: max, group: .CPU, type: .temperature, platforms: Platform.all, isComputed: true))
            }
        }
        if !gpuSensors.isEmpty {
            let value = gpuSensors.reduce(0, +) / Double(gpuSensors.count)
            list.append(Sensor(key: "Average GPU", name: "Average GPU", value: value, group: .GPU, type: .temperature, platforms: Platform.all, isComputed: true))
            if let max = gpuSensors.max() {
                list.append(Sensor(key: "Hottest GPU", name: "Hottest GPU", value: max, group: .GPU, type: .temperature, platforms: Platform.all, isComputed: true))
            }
        }
        if !fanSensors.isEmpty && fanSensors.count > 1 {
            if let f = fanSensors.max(by: { $0.value < $1.value }) as? Fan {
                list.append(Fan(id: -1, key: "Fastest fan", name: "Fastest fan", minSpeed: f.minSpeed, maxSpeed: f.maxSpeed, value: f.value, mode: .automatic, isComputed: true))
            }
        }
        
        // Init total power since launched, only if Total Power sensor is available
        if sensors.contains(where: { $0.key == "PSTR"}) {
            list.append(Sensor(key: "Total System Consumption", name: "Total System Consumption", value: 0, group: .sensor, type: .energy, platforms: Platform.all, isComputed: true))
            list.append(Sensor(key: "Average System Total", name: "Average System Total", value: 0, group: .sensor, type: .power, platforms: Platform.all, isComputed: true))
        }
        
        return list.filter({ (s: Sensor_p) -> Bool in
            switch s.type {
            case .temperature:
                return s.value < 110 && s.value >= 0
            case .voltage:
                return s.value < 300 && s.value >= 0
            case .current:
                return s.value < 100 && s.value >= 0
            default: return true
            }
        }).sorted { $0.key.lowercased() < $1.key.lowercased() }
    }
    
    public func unknownCallback() {
        self.readLock.lock()
        defer { self.readLock.unlock() }
        
        let state = Store.shared.bool(key: "Sensors_unknown", defaultValue: false)
        self.unknownSensorsState = state
        if state {
            let existing = Set(self.list.sensors.map { $0.key })
            let unknownSensors = self.loadUnknownSensors(excluding: existing)
            self.updateSensorList { current in
                let keys = Set(current.map { $0.key })
                return current + unknownSensors.filter { !keys.contains($0.key) }
            }
        } else {
            self.updateSensorList { current in
                current.filter { $0.group != .unknown }
            }
        }
    }
}

// MARK: - Fans

extension SensorsReader {
    private func loadFans(_ count: Int) -> [Sensor_p] {
        debug("Found \(Int(count)) fans", log: self.log)
        
        var list: [Fan] = []
        for i in 0..<Int(count) {
            var name = SMC.shared.getStringValue("F\(i)ID")
            var mode: FanMode
            
            if name == nil && count == 2 {
                switch i {
                case 0:
                    name = localizedString("Left fan")
                case 1:
                    name = localizedString("Right fan")
                default: break
                }
            }
            
            if let md = SMC.shared.getValue(SMC.shared.fanModeKey(i)), let parsed = FanMode(rawValue: Int(md)) {
                mode = parsed.isAutomatic ? .automatic : parsed
            } else {
                mode = self.getFanMode(i)
            }
            
            list.append(Fan(
                id: i,
                key: "F\(i)Ac",
                name: name ?? "\(localizedString("Fan")) #\(i)",
                minSpeed: SMC.shared.getValue("F\(i)Mn") ?? 1,
                maxSpeed: SMC.shared.getValue("F\(i)Mx") ?? 1,
                value: SMC.shared.getValue("F\(i)Ac") ?? 0,
                mode: mode
            ))
        }
        
        return list
    }
    
    private func getFanMode(_ id: Int) -> FanMode {
        #if arch(arm64)
        // Apple Silicon: Read F%dMd directly
        // Mode values: 0 = auto, 1 = manual, 3 = system (treated as auto for UI)
        let modeValue = Int(SMC.shared.getValue(SMC.shared.fanModeKey(id)) ?? 0)
        return modeValue == 1 ? .forced : .automatic
        #else
        // Legacy Intel: Use FS! bitmask
        // Bitmask: 0 = all auto, 1 = fan 0 forced, 2 = fan 1 forced, 3 = both forced
        let fansMode: Int = Int(SMC.shared.getValue("FS! ") ?? 0)
        var mode: FanMode = .automatic
        
        if fansMode == 0 {
            mode = .automatic
        } else if fansMode == 3 {
            mode = .forced
        } else if fansMode == 1 && id == 0 {
            mode = .forced
        } else if fansMode == 2 && id == 1 {
            mode = .forced
        }
        
        return mode
        #endif
    }
}

// MARK: - HID sensors

extension SensorsReader {
    private func m1Preset(type: SensorType) -> (Int32, Int32, Int32) {
        var page: Int32 = 0
        var usage: Int32 = 0
        var eventType: Int32 = kIOHIDEventTypeTemperature
        
        //  usagePage:
        //    kHIDPage_AppleVendor                        = 0xff00,
        //    kHIDPage_AppleVendorTemperatureSensor       = 0xff05,
        //    kHIDPage_AppleVendorPowerSensor             = 0xff08,
        //    kHIDPage_GenericDesktop
        //
        //  usage:
        //    kHIDUsage_AppleVendor_TemperatureSensor     = 0x0005,
        //    kHIDUsage_AppleVendorPowerSensor_Current    = 0x0002,
        //    kHIDUsage_AppleVendorPowerSensor_Voltage    = 0x0003,
        //    kHIDUsage_GD_Keyboard
        //
        
        switch type {
        case .temperature:
            page = 0xff00
            usage = 0x0005
            eventType = kIOHIDEventTypeTemperature
        case .current:
            page = 0xff08
            usage = 0x0002
            eventType = kIOHIDEventTypePower
        case .voltage:
            page = 0xff08
            usage = 0x0003
            eventType = kIOHIDEventTypePower
        case .power, .energy, .fan: break
        }
        
        return (page, usage, eventType)
    }
    
    private func initHIDSensors() -> [Sensor] {
        var list: [Sensor] = []
        
        for typ in SensorsReader.HIDtypes {
            let (page, usage, type) = self.m1Preset(type: typ)
            if let sensors = AppleSiliconSensors(page, usage, type) {
                sensors.forEach { (key, value) in
                    guard let key = key as? String, let value = value as? Double else {
                        return
                    }
                    var name: String = key
                    
                    HIDSensorsList.forEach { (s: Sensor) in
                        if s.key.contains("%") {
                            var index = 1
                            for i in 0..<64 {
                                if s.key.replacingOccurrences(of: "%", with: "\(i)") == key {
                                    name = s.name.replacingOccurrences(of: "%", with: "\(index)")
                                }
                                index += 1
                            }
                        } else if s.key == key {
                            name = s.name
                        }
                    }
                    
                    list.append(Sensor(
                        key: key,
                        name: name,
                        value: value,
                        group: .hid,
                        type: typ,
                        platforms: Platform.all
                    ))
                }
            }
        }
        
        let socSensors = list.filter({ $0.key.hasPrefix("SOC MTR Temp") }).map{ $0.value }
        if !socSensors.isEmpty {
            let value = socSensors.reduce(0, +) / Double(socSensors.count)
            list.append(Sensor(key: "Average SOC", name: "Average SOC", value: value, group: .hid, type: .temperature, platforms: Platform.all))
            if let max = socSensors.max() {
                list.append(Sensor(key: "Hottest SOC", name: "Hottest SOC", value: max, group: .hid, type: .temperature, platforms: Platform.all))
            }
        }
        
        return list.filter({ (s: Sensor_p) -> Bool in
            switch s.type {
            case .temperature:
                return s.value < 110 && s.value >= 0
            case .voltage:
                return s.value < 300 && s.value >= 0
            case .current:
                return s.value < 100 && s.value >= 0
            default: return true
            }
        }).sorted { $0.key.lowercased() < $1.key.lowercased() }
    }
    
    public func HIDCallback() {
        self.readLock.lock()
        defer { self.readLock.unlock() }
        
        let state = Store.shared.bool(key: "Sensors_hid", defaultValue: false)
        self.hidState = state
        if state {
            let hidSensors = self.initHIDSensors()
            self.updateSensorList { current in
                let existing = Set(current.map { $0.key })
                return current + hidSensors.filter { !existing.contains($0.key) }
            }
        } else {
            self.resetHIDSensors()
            self.updateSensorList { current in
                current.filter { $0.group != .hid }
            }
        }
    }
}

// MARK: - Apple Silicon power sensors

extension SensorsReader {
    private func getChannels() -> CFMutableDictionary? {
        let channelNames: [(String, String?)] = [("Energy Model", nil)]
        
        var channels: [CFDictionary] = []
        for (gname, sname) in channelNames {
            let channel = IOReportCopyChannelsInGroup(gname as CFString?, sname as CFString?, 0, 0, 0)
            guard let channel = channel?.takeRetainedValue() else { continue }
            channels.append(channel)
        }
        
        guard let chan = channels.first else { return nil }
        for i in 1..<channels.count {
            IOReportMergeChannels(chan, channels[i], nil)
        }
        
        let size = CFDictionaryGetCount(chan)
        guard let channel = CFDictionaryCreateMutableCopy(kCFAllocatorDefault, size, chan),
              let chan = channel as? [String: Any], chan["IOReportChannels"] != nil else {
            return nil
        }
        
        return channel
    }
    
    private func ensureIOReport() -> Bool {
        if self.subscription != nil && self.channels != nil { return true }
        guard !self.ioReportUnavailable else { return false }
        guard let channels = self.getChannels() else {
            self.ioReportUnavailable = true
            return false
        }
        var dict: Unmanaged<CFMutableDictionary>?
        guard let subscription = IOReportCreateSubscription(nil, channels, &dict, 0, nil) else {
            self.ioReportUnavailable = true
            return false
        }
        dict?.release()
        self.channels = channels
        self.subscription = subscription
        return true
    }
    
    private func initIOSensors() -> [Sensor] {
        return [
            Sensor(key: "CPU Power", name: "CPU Power", value: 0, group: .CPU, type: .power, platforms: Platform.apple, isComputed: true),
            Sensor(key: "GPU Power", name: "GPU Power", value: 0, group: .GPU, type: .power, platforms: Platform.apple, isComputed: true),
            Sensor(key: "ANE Power", name: "ANE Power", value: 0, group: .system, type: .power, platforms: Platform.apple, isComputed: true),
            Sensor(key: "RAM Power", name: "RAM Power", value: 0, group: .system, type: .power, platforms: Platform.apple, isComputed: true),
            Sensor(key: "PCI Power", name: "PCI Power", value: 0, group: .system, type: .power, platforms: Platform.apple, isComputed: true)
        ]
    }
    
    private static func appleSiliconPower(currentEnergy: Double, previousEnergy: Double, elapsed: TimeInterval) -> Double {
        guard elapsed > 0, currentEnergy >= previousEnergy else { return 0 }
        return (currentEnergy - previousEnergy) / elapsed
    }
    
    private func IOSensors() -> (Double, Double, Double, Double, Double)? {
        guard self.ensureIOReport(),
              let subscription = self.subscription,
              let channels = self.channels,
              let reportSample = IOReportCreateSamples(subscription, channels, nil)?.takeRetainedValue(),
              let dict = reportSample as? [String: Any],
              let channelsList = dict["IOReportChannels"] as? NSArray else {
            return nil
        }
        let items = channelsList as CFArray
        let now = Date()
        
        let prevCPU = self.powers.CPU
        let prevGPU = self.powers.GPU
        let prevANE = self.powers.ANE
        let prevRAM = self.powers.RAM
        let prevPCI = self.powers.PCI
        
        for i in 0..<CFArrayGetCount(items) {
            let dict = CFArrayGetValueAtIndex(items, i)
            let item = unsafeBitCast(dict, to: CFDictionary.self)
            
            guard let group = IOReportChannelGetGroup(item)?.takeUnretainedValue() as? String,
                  group == "Energy Model",
                  let channel = IOReportChannelGetChannelName(item)?.takeUnretainedValue() as? String,
                  let unit = IOReportChannelGetUnitLabel(item)?.takeUnretainedValue() as? String else { continue }
            
            let value = Double(IOReportSimpleGetIntegerValue(item, 0))
            
            if channel.hasSuffix("CPU Energy") {
                self.powers.CPU = value.power(unit)
            } else if channel.hasSuffix("GPU Energy") {
                self.powers.GPU = value.power(unit)
            } else if channel.starts(with: "ANE") {
                self.powers.ANE = value.power(unit)
            } else if channel.starts(with: "DRAM") {
                self.powers.RAM = value.power(unit)
            } else if channel.starts(with: "PCI") && channel.hasSuffix("Energy") {
                self.powers.PCI = value.power(unit)
            }
        }
        
        guard let lastIOSensorsRead = self.lastIOSensorsRead else {
            self.lastIOSensorsRead = now
            return nil
        }
        let elapsed = now.timeIntervalSince(lastIOSensorsRead)
        defer { self.lastIOSensorsRead = now }
        return (
            Self.appleSiliconPower(currentEnergy: self.powers.CPU, previousEnergy: prevCPU, elapsed: elapsed),
            Self.appleSiliconPower(currentEnergy: self.powers.GPU, previousEnergy: prevGPU, elapsed: elapsed),
            Self.appleSiliconPower(currentEnergy: self.powers.ANE, previousEnergy: prevANE, elapsed: elapsed),
            Self.appleSiliconPower(currentEnergy: self.powers.RAM, previousEnergy: prevRAM, elapsed: elapsed),
            Self.appleSiliconPower(currentEnergy: self.powers.PCI, previousEnergy: prevPCI, elapsed: elapsed)
        )
    }
}
