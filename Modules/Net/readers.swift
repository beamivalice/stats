//
//  readers.swift
//  Net
//
//  Created by Serhiy Mytrovtsiy on 24/05/2020.
//  Using Swift 5.0.
//  Running on macOS 10.15.
//
//  Copyright © 2020 Serhiy Mytrovtsiy. All rights reserved.
//

import Cocoa
import Darwin
import Kit
import SystemConfiguration
import CoreWLAN
import CoreLocation

// swiftlint:disable control_statement
extension CWPHYMode: @retroactive CustomStringConvertible {
    public var description: String {
        switch(self) {
        case .mode11a:  return "802.11a"
        case .mode11ac: return "802.11ac"
        case .mode11b:  return "802.11b"
        case .mode11g:  return "802.11g"
        case .mode11n:  return "802.11n"
        case .mode11ax: return "802.11ax"
        case .mode11be: return "802.11be"
        case .modeNone: return "none"
        @unknown default: return "unknown"
        }
    }
}

extension CWInterfaceMode: @retroactive CustomStringConvertible {
    public var description: String {
        switch(self) {
        case .hostAP:       return "AP"
        case .IBSS:         return "Adhoc"
        case .station:      return "Station"
        case .none:         return "none"
        @unknown default:   return "unknown"
        }
    }
}

extension CWSecurity: @retroactive CustomStringConvertible {
    public var description: String {
        switch(self) {
        case .none:               return "none"
        case .WEP:                return "WEP"
        case .wpaPersonal:        return "WPA Personal"
        case .wpaPersonalMixed:   return "WPA Personal Mixed"
        case .wpa2Personal:       return "WPA2 Personal"
        case .personal:           return "Personal"
        case .dynamicWEP:         return "Dynamic WEP"
        case .wpaEnterprise:      return "WPA Enterprise"
        case .wpaEnterpriseMixed: return "WPA Enterprise Mixed"
        case .wpa2Enterprise:     return "WPA2 Enterprise"
        case .enterprise:         return "Enterprise"
        case .unknown:            return "unknown"
        case .wpa3Personal:       return "WPA3 Personal"
        case .wpa3Enterprise:     return "WPA3 Enterprise"
        case .wpa3Transition:     return "WPA3 Transition"
        default:                  return "unknown"
        }
    }
}

extension CWChannelBand: @retroactive CustomStringConvertible {
    public var description: String {
        switch(self) {
        case .band2GHz:     return "2 GHz"
        case .band5GHz:     return "5 GHz"
        case .band6GHz:     return "6 GHz"
        case .bandUnknown:  return "unknown"
        @unknown default:   return "unknown"
        }
    }
}

extension CWChannelWidth: @retroactive CustomStringConvertible {
    public var description: String {
        switch(self) {
        case .width20MHz:   return "20 MHz"
        case .width40MHz:   return "40 MHz"
        case .width80MHz:   return "80 MHz"
        case .width160MHz:  return "160 MHz"
        case .widthUnknown: return "unknown"
        @unknown default:   return "unknown"
        }
    }
}
// swiftlint:enable control_statement

extension CWChannel {
    override public var description: String {
        return "\(self.channelNumber) (\(self.channelBand), \(self.channelWidth))"
    }
}

internal class UsageReader: Reader<Network_Usage>, CWEventDelegate, CLLocationManagerDelegate {
    private var reachability: Reachability = Reachability(start: true)
    private let variablesQueue = DispatchQueue(label: "eu.exelban.NetworkUsageReader")
    private var _usage: Network_Usage = Network_Usage()
    public var usage: Network_Usage {
        get { self.variablesQueue.sync { self._usage } }
        set { self.variablesQueue.sync { self._usage = newValue } }
    }
    
    private let virtualInterfacePrefixes = ["utun", "ipsec", "ppp", "tun", "tap", "gif", "stf", "wg"]
    
    // The primary interface is a configd round trip; it is cached and dropped on reachability changes
    // because `interfaceID` falls back to it on every access when no interface is pinned in settings.
    private let primaryInterfaceLock = NSLock()
    private var primaryInterfaceCache: (name: String, at: TimeInterval)?
    private var primaryInterface: String {
        get {
            let now = ProcessInfo.processInfo.systemUptime
            self.primaryInterfaceLock.lock()
            defer { self.primaryInterfaceLock.unlock() }
            if let cache = self.primaryInterfaceCache, now - cache.at < 15 {
                return cache.name
            }
            var name = ""
            if let global = SCDynamicStoreCopyValue(nil, "State:/Network/Global/IPv4" as CFString), let primary = global["PrimaryInterface"] as? String {
                name = primary
                if self.isVirtualInterface(primary), let physical = self.physicalInterface() {
                    name = physical
                }
            }
            self.primaryInterfaceCache = (name, now)
            return name
        }
    }
    
    private func invalidatePrimaryInterface() {
        self.primaryInterfaceLock.lock()
        self.primaryInterfaceCache = nil
        self.vpnConnectionCache = nil
        self.primaryInterfaceLock.unlock()
        self.lastInterfaceInfoTS = 0
    }
    
    // Link rate (a CoreWLAN XPC call for Wi-Fi, an SCNetwork scan for Ethernet) only feeds the spike filter and the
    // details view, so it is refreshed every 10 seconds instead of once per address entry per tick.
    private var transmitRateCache: (interface: String, rate: Double?, at: TimeInterval)?
    private var vpnConnectionCache: (active: Bool, at: TimeInterval)?
    private var lastInterfaceInfoTS: TimeInterval = 0
    private static let interfaceInfoInterval: TimeInterval = 5
    private var sysctlBuffer: [UInt8] = []
    
    private var interfaceID: String {
        get { Store.shared.string(key: "Network_interface", defaultValue: self.primaryInterface) }
        set { Store.shared.set(key: "Network_interface", value: newValue) }
    }
    private let readLock = NSLock()
    private var lastInterfaceID: String = ""
    private var lastReader: String?
    private var previousCounters: Bandwidth?
    private var usingNettop: Bool = false
    private var nettopInterval: Int = 1
    private var lastNettopSeq: UInt64 = 0
    private var lastNettopUptime: TimeInterval = 0
    
    private func isVirtualInterface(_ name: String) -> Bool {
        return self.virtualInterfacePrefixes.contains(where: { name.hasPrefix($0) })
    }
    
    private func physicalInterface() -> String? {
        if let setup = SCDynamicStoreCopyValue(nil, "Setup:/Network/Global/IPv4" as CFString), let order = setup["ServiceOrder"] as? [String] {
            for serviceID in order {
                guard let service = SCDynamicStoreCopyValue(nil, "State:/Network/Service/\(serviceID)/IPv4" as CFString) as? [String: Any],
                      service["Router"] != nil, let name = service["InterfaceName"] as? String, !self.isVirtualInterface(name) else {
                    continue
                }
                return name
            }
        }
        
        var interfaceAddresses: UnsafeMutablePointer<ifaddrs>? = nil
        guard getifaddrs(&interfaceAddresses) == 0 else { return nil }
        defer { freeifaddrs(interfaceAddresses) }
        
        var pointer = interfaceAddresses
        while let current = pointer {
            defer { pointer = current.pointee.ifa_next }
            let flags = Int32(current.pointee.ifa_flags)
            guard flags & IFF_UP != 0, flags & IFF_RUNNING != 0, flags & IFF_LOOPBACK == 0, flags & IFF_POINTOPOINT == 0,
                  let addr = current.pointee.ifa_addr, addr.pointee.sa_family == UInt8(AF_INET) else {
                continue
            }
            let name = String(cString: current.pointee.ifa_name)
            if !self.isVirtualInterface(name) {
                return name
            }
        }
        
        return nil
    }
    
    private var reader: String {
        get { Store.shared.string(key: "Network_reader", defaultValue: "interface") }
    }
    
    private var vpnConnection: Bool {
        let now = ProcessInfo.processInfo.systemUptime
        self.primaryInterfaceLock.lock()
        if let cache = self.vpnConnectionCache, now - cache.at < 5 {
            self.primaryInterfaceLock.unlock()
            return cache.active
        }
        self.primaryInterfaceLock.unlock()
        
        var active = false
        if let settings = CFNetworkCopySystemProxySettings()?.takeRetainedValue() as? [String: Any], let scopes = settings["__SCOPED__"] as? [String: Any] {
            active = scopes.keys.contains(where: { $0.contains("tap") || $0.contains("tun") || $0.contains("ppp") || $0.contains("ipsec") })
        }
        self.primaryInterfaceLock.lock()
        self.vpnConnectionCache = (active, now)
        self.primaryInterfaceLock.unlock()
        return active
    }
    
    private var VPNMode: Bool {
        get { Store.shared.bool(key: "Network_VPNMode", defaultValue: false) }
    }
    private var publicIPState: Bool {
        get { Store.shared.bool(key: "Network_publicIP", defaultValue: true) }
    }
    
    private var usageResetInterval: AppUpdateInterval? {
        AppUpdateInterval(rawValue: Store.shared.string(key: "Network_usageReset", defaultValue: AppUpdateInterval.never.rawValue))
    }
    private var nextUsageResetDate: Date? {
        get {
            let ts = Store.shared.int(key: "Network_usageReset_next", defaultValue: 0)
            return ts == 0 ? nil : Date(timeIntervalSince1970: TimeInterval(ts))
        }
        set {
            if let newValue {
                Store.shared.set(key: "Network_usageReset_next", value: Int(newValue.timeIntervalSince1970))
            } else {
                Store.shared.remove("Network_usageReset_next")
            }
        }
    }
    
    private let wifiClient = CWWiFiClient.shared()
    private var listeningForWifiEvents: Bool = false
    
    private var locationManager: CLLocationManager?
    
    private var lastDetailsReadTS: Date = .distantPast
    // interface details (name, MAC, DNS) cost ~25 ms of SystemConfiguration work; they are re-read on every
    // reachability change and interface switch, so the periodic refresh only needs to catch slow drift
    private static let detailsInterval: TimeInterval = 60
    
    private let detailsQueue = DispatchQueue(label: "eu.exelban.NetworkDetailsReader")
    private var _detailsInProgress: Bool = false
    private var detailsInProgress: Bool {
        get { self.variablesQueue.sync { self._detailsInProgress } }
        set { self.variablesQueue.sync { self._detailsInProgress = newValue } }
    }
    
    public override func setup() {
        self.reachability.reachable = { [weak self] in
            guard let self else { return }
            self.invalidatePrimaryInterface()
            if self.active {
                self.getPublicIP()
                self.getDetails()
                self.getWiFiDetails()
            }
        }
        self.reachability.unreachable = { [weak self] in
            guard let self else { return }
            self.invalidatePrimaryInterface()
            if self.active {
                self.resetWiFiDetails()
                let usage = self.variablesQueue.sync {
                    self.previousCounters = nil
                    self._usage.reset()
                    return self._usage
                }
                self.callback(usage)
            }
        }
        
        NotificationCenter.default.addObserver(self, selector: #selector(self.refreshPublicIP), name: .refreshPublicIP, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(self.resetTotalNetworkUsage), name: .resetTotalNetworkUsage, object: nil)
        
        DispatchQueue.global(qos: .background).asyncAfter(deadline: .now() + 1) { [weak self] in
            guard let self else { return }
            if self.active {
                self.getPublicIP()
                self.getDetails()
            }
        }
        
        if let usage = self.value {
            self.usage = usage
            self.usage.bandwidth = Bandwidth()
        }
        
        self.checkUsageReset()
    }
    
    public override func terminate() {
        self.releaseNettop()
        self.resetWiFiDetails()
        self.reachability.stop()
        self.reachability.reachable = {}
        self.reachability.unreachable = {}
        self.stopListeningForWifiEvents()
        self.wifiClient.delegate = nil
    }
    
    public override func start() {
        let restarting = !self.active
        self.variablesQueue.sync {
            if restarting {
                self.previousCounters = nil
                self._usage.bandwidth = Bandwidth()
            }
            self._usage.wifiLocationAuthorization = nil
        }
        if restarting {
            self.lastInterfaceInfoTS = 0
        }
        super.start()
        self.wifiClient.delegate = self
        self.startListeningForWifiEvents()
        DispatchQueue.main.async { [weak self] in
            guard let self, self.active else { return }
            self.observeWiFiLocationAuthorization()
        }
    }
    
    public override func pause() {
        super.pause()
        self.releaseNettop()
    }
    
    public override func stop() {
        super.stop()
        self.releaseNettop()
        self.resetWiFiDetails()
        self.stopListeningForWifiEvents()
        self.wifiClient.delegate = nil
    }
    
    private func releaseNettop() {
        self.primaryInterfaceLock.lock()
        let wasUsing = self.usingNettop
        self.usingNettop = false
        self.lastNettopSeq = 0
        self.lastNettopUptime = 0
        self.primaryInterfaceLock.unlock()
        if wasUsing {
            NettopStream.shared.release("usage")
        }
    }
    
    public override func read() {
        guard self.readLock.try() else { return }
        defer { self.readLock.unlock() }
        self.checkUsageReset()
        
        let interfaceID = self.interfaceID
        let reader = self.reader
        let sourceChanged = interfaceID != self.lastInterfaceID || reader != self.lastReader
        self.lastReader = reader
        if interfaceID != self.lastInterfaceID {
            self.lastInterfaceID = interfaceID
            self.resetWiFiDetails()
            self.lastDetailsReadTS = .distantPast
            self.lastInterfaceInfoTS = 0
        }
        
        self.requestDetails(interfaceID: interfaceID)
        
        let interval = self.interval ?? 1
        let current: Bandwidth?
        var rateScale: Double = 1.0
        if reader == "interface" {
            self.releaseNettop()
            current = self.readInterfaceBandwidth(interfaceID)
        } else {
            self.readInterfaceStatusIfNeeded(interfaceID)
            let result = self.readProcessBandwidth(interval: interval, sourceChanged: sourceChanged)
            if result.skipPublish {
                return
            }
            current = result.bandwidth
            rateScale = result.rateScale
        }
        
        let adjustForVPN = self.VPNMode && self.vpnConnection
        let reachable = self.reachability.isReachable
        let usage = self.variablesQueue.sync {
            // drop one-shot counter jumps (e.g. on reconnect) that exceed what the link can physically deliver
            let maxDelta: Int64
            if let rate = self._usage.interface?.transmitRate, rate > 0 {
                maxDelta = Int64(rate * 1_000_000 / 8 * 1.5 * max(interval, interval / max(rateScale, 0.1))) // 50% headroom over negotiated link rate
            } else {
                maxDelta = Int64(12_500_000_000 * max(interval, interval / max(rateScale, 0.1))) // 100 Gbps fallback when link rate is unknown
            }
            var delta = Bandwidth()
            if !sourceChanged, let previous = self.previousCounters, let current {
                delta.upload = max(0, current.upload - previous.upload)
                delta.download = max(0, current.download - previous.download)
                if delta.upload > maxDelta { delta.upload = 0 }
                if delta.download > maxDelta { delta.download = 0 }
            }
            self.previousCounters = current
            self._usage.total.upload += delta.upload
            self._usage.total.download += delta.download
            if rateScale < 1.0 {
                delta.upload = Int64((Double(delta.upload) * rateScale).rounded())
                delta.download = Int64((Double(delta.download) * rateScale).rounded())
            }
            if adjustForVPN {
                delta.upload /= 2
                delta.download /= 2
            }
            self._usage.bandwidth = delta
            self._usage.status = reachable
            return self._usage
        }
        self.callback(usage)
    }
    
    private func readInterfaceBandwidth(_ interfaceID: String) -> Bandwidth? {
        self.readInterfaceStatusIfNeeded(interfaceID)
        return self.getBytesInfo(interfaceID)
    }
    
    private func readInterfaceStatusIfNeeded(_ interfaceID: String) {
        guard !interfaceID.isEmpty else { return }
        let now = ProcessInfo.processInfo.systemUptime
        if self.lastInterfaceInfoTS != 0 && now - self.lastInterfaceInfoTS < Self.interfaceInfoInterval {
            return
        }
        self.lastInterfaceInfoTS = now
        self.readInterfaceStatus(interfaceID, now: now)
    }
    
    private func readInterfaceStatus(_ interfaceID: String, now: TimeInterval) {
        var interfaceAddresses: UnsafeMutablePointer<ifaddrs>? = nil
        guard getifaddrs(&interfaceAddresses) == 0 else { return }
        defer { freeifaddrs(interfaceAddresses) }
        
        var found = false
        var status = false
        var transmitRate: Double? = nil
        var ipv4: String? = nil
        var ipv6: String? = nil
        var needTransmitRate = true
        
        if let cache = self.transmitRateCache, cache.interface == interfaceID, now - cache.at < 10 {
            transmitRate = cache.rate
            needTransmitRate = false
        }
        
        interfaceID.withCString { cName in
            var pointer = interfaceAddresses
            while let current = pointer {
                defer { pointer = current.pointee.ifa_next }
                guard let ifaName = current.pointee.ifa_name, strcmp(ifaName, cName) == 0 else {
                    continue
                }
                found = true
                status = (current.pointee.ifa_flags & UInt32(IFF_UP)) != 0
                
                if needTransmitRate {
                    if let wifiInterface = CWWiFiClient.shared().interface(withName: interfaceID) {
                        transmitRate = wifiInterface.transmitRate()
                        self.transmitRateCache = (interfaceID, transmitRate, now)
                        needTransmitRate = false
                    } else if let address = current.pointee.ifa_addr, address.pointee.sa_family == UInt8(AF_LINK) {
                        var rate: Double = 0
                        if let raw = current.pointee.ifa_data {
                            let ifData = raw.assumingMemoryBound(to: if_data.self).pointee
                            let baud = UInt64(ifData.ifi_baudrate)
                            if baud > 0 && baud < UInt32.max {
                                rate = Double(baud) / 1_000_000.0
                            }
                        }
                        if rate == 0 {
                            rate = self.readEthernetTransmitRate(interfaceID) ?? 0
                        }
                        transmitRate = rate
                        self.transmitRateCache = (interfaceID, transmitRate, now)
                        needTransmitRate = false
                    }
                }
                
                if let ifaAddr = current.pointee.ifa_addr {
                    let family = ifaAddr.pointee.sa_family
                    if family == UInt8(AF_INET) || family == UInt8(AF_INET6) {
                        var ip = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                        if getnameinfo(ifaAddr, socklen_t(ifaAddr.pointee.sa_len), &ip, socklen_t(ip.count), nil, 0, NI_NUMERICHOST) == 0 {
                            let ipStr = String(cString: ip)
                            if !ipStr.isEmpty {
                                if family == UInt8(AF_INET) {
                                    ipv4 = ipStr
                                } else {
                                    ipv6 = ipStr
                                }
                            }
                        }
                    }
                }
            }
        }
        
        guard found else { return }
        self.variablesQueue.sync {
            if self._usage.interface?.BSDName == interfaceID {
                self._usage.interface?.status = status
                if let transmitRate {
                    self._usage.interface?.transmitRate = transmitRate
                }
            }
            if let ipv4, self._usage.laddr.v4 != ipv4 {
                self._usage.laddr.v4 = ipv4
            }
            if let ipv6, self._usage.laddr.v6 != ipv6 {
                self._usage.laddr.v6 = ipv6
            }
        }
    }
    
    private func readEthernetTransmitRate(_ interfaceID: String) -> Double? {
        for interface in SCNetworkInterfaceCopyAll() as NSArray {
            let interface = interface as! SCNetworkInterface
            guard let name = SCNetworkInterfaceGetBSDName(interface), name as String == interfaceID,
                  SCNetworkInterfaceGetInterfaceType(interface) == kSCNetworkInterfaceTypeEthernet else {
                continue
            }
            
            var active: Unmanaged<CFDictionary>?
            guard SCNetworkInterfaceCopyMediaOptions(interface, nil, &active, nil, false),
                  let media = active?.takeRetainedValue() as? [String: Any],
                  let subType = media[kSCPropNetEthernetMediaSubType as String] as? String else {
                return nil
            }
            
            return self.ethernetTransmitRate(from: subType)
        }
        
        return nil
    }
    
    private func readProcessBandwidth(interval: TimeInterval, sourceChanged: Bool) -> (bandwidth: Bandwidth?, rateScale: Double, skipPublish: Bool) {
        guard self.active else { return (nil, 1.0, false) }
        let desiredInterval = max(1, Int(interval.rounded()))
        self.primaryInterfaceLock.lock()
        let needAcquire = !self.usingNettop || self.nettopInterval != desiredInterval
        if needAcquire {
            self.usingNettop = true
            self.nettopInterval = desiredInterval
        }
        if sourceChanged {
            self.lastNettopSeq = 0
            self.lastNettopUptime = 0
        }
        let prevSeq = self.lastNettopSeq
        let prevUptime = self.lastNettopUptime
        self.primaryInterfaceLock.unlock()
        
        if needAcquire {
            NettopStream.shared.acquire("usage", interval: desiredInterval, captureProcesses: false)
        }
        
        guard let snap = NettopStream.shared.usageSnapshot() else {
            return (nil, 1.0, false)
        }
        
        if prevSeq != 0 && snap.seq == prevSeq {
            let age = ProcessInfo.processInfo.systemUptime - snap.uptime
            if age < interval * 2.0 && self.previousCounters != nil {
                return (nil, 1.0, true)
            }
            return (Bandwidth(upload: snap.cumulativeUpload, download: snap.cumulativeDownload), 1.0, false)
        }
        
        var rateScale: Double = 1.0
        if prevSeq != 0 && snap.seq > prevSeq {
            let frames = snap.seq - prevSeq
            let elapsed = snap.uptime - prevUptime
            if frames > 1 && elapsed > interval * 1.25 {
                rateScale = interval / elapsed
            }
        }
        
        self.primaryInterfaceLock.lock()
        if self.usingNettop {
            self.lastNettopSeq = snap.seq
            self.lastNettopUptime = snap.uptime
        }
        self.primaryInterfaceLock.unlock()
        
        return (Bandwidth(upload: snap.cumulativeUpload, download: snap.cumulativeDownload), rateScale, false)
    }
    
    private func requestDetails(interfaceID: String) {
        guard !interfaceID.isEmpty, !self.detailsInProgress else { return }
        if Date().timeIntervalSince(self.lastDetailsReadTS) < Self.detailsInterval { return }
        
        self.detailsInProgress = true
        self.detailsQueue.async { [weak self] in
            guard let self else { return }
            self.getDetails()
            self.detailsInProgress = false
        }
    }
    
    public func getDetails() {
        let interfaceID = self.interfaceID
        guard !interfaceID.isEmpty else { return }
        
        let now = Date()
        if now.timeIntervalSince(self.lastDetailsReadTS) < Self.detailsInterval { return }
        
        var found = false
        var displayNameStr: String? = nil
        var addressStr: String? = nil
        var connType: Network_t? = nil
        for interface in SCNetworkInterfaceCopyAll() as NSArray {
            let iface = interface as! SCNetworkInterface
            if let bsdName = SCNetworkInterfaceGetBSDName(iface), bsdName as String == interfaceID,
               let type = SCNetworkInterfaceGetInterfaceType(iface),
               let displayName = SCNetworkInterfaceGetLocalizedDisplayName(iface),
               let address = SCNetworkInterfaceGetHardwareAddressString(iface) {
                displayNameStr = displayName as String
                addressStr = address as String
                found = true
                
                switch type {
                case kSCNetworkInterfaceTypeEthernet:
                    connType = .ethernet
                case kSCNetworkInterfaceTypeIEEE80211, kSCNetworkInterfaceTypeWWAN:
                    connType = .wifi
                case kSCNetworkInterfaceTypeBluetooth:
                    connType = .bluetooth
                default:
                    connType = .other
                }
            }
        }
        
        var dnsServers: [String]? = nil
        if let prefs = SCPreferencesCreate(nil, "Stats" as CFString, nil), let services = SCNetworkServiceCopyAll(prefs) as? [SCNetworkService] {
            for service in services {
                if let interface = SCNetworkServiceGetInterface(service), let name = SCNetworkInterfaceGetBSDName(interface), name as String == interfaceID,
                   let serviceID = SCNetworkServiceGetServiceID(service) {
                    let key = "State:/Network/Service/\(serviceID)/DNS" as CFString
                    if let settings = SCDynamicStoreCopyValue(nil, key) as? [String: Any] {
                        dnsServers = settings["ServerAddresses"] as? [String] ?? []
                    }
                }
            }
        }
        
        let shouldReadWiFi: Bool = self.variablesQueue.sync {
            if let dnsServers {
                self._usage.dns = dnsServers
            }
            guard found else {
                self._usage.interface = nil
                self._usage.connectionType = nil
                self._usage.wifiDetails.reset()
                return false
            }
            if self._usage.interface?.BSDName != interfaceID {
                self._usage.interface = Network_interface(BSDName: interfaceID)
            }
            if let displayNameStr {
                self._usage.interface?.displayName = displayNameStr
            }
            if let addressStr {
                self._usage.interface?.address = addressStr
            }
            self._usage.connectionType = connType
            if connType != .wifi {
                self._usage.wifiDetails.reset()
            }
            if !self.isUsableSSID(self._usage.wifiDetails.ssid) {
                self._usage.wifiDetails.ssid = nil
            }
            return (self._usage.connectionType == .wifi && self._usage.wifiDetails.ssid == nil) || self._usage.wifiDetails.ssid?.isEmpty == true
        }
        
        if shouldReadWiFi {
            self.getWiFiDetails()
        }
        
        self.lastDetailsReadTS = Date()
    }
    
    private func getWiFiDetails() {
        let (isWifi, authState) = self.variablesQueue.sync {
            (self._usage.connectionType == .wifi, self._usage.wifiLocationAuthorization)
        }
        guard isWifi else { return }
        let interfaceID = self.interfaceID
        
        if let interface = CWWiFiClient.shared().interface(withName: interfaceID) {
            let ssid = authState == .authorized ? interface.ssid() : nil
            let usableSSID = (ssid != nil && self.isUsableSSID(ssid)) ? ssid : nil
            let bssid = authState == .authorized ? interface.bssid() : nil
            let countryCode = interface.countryCode()
            let rssi = interface.rssiValue()
            let noise = interface.noiseMeasurement()
            let standard = interface.activePHYMode().description
            let mode = interface.interfaceMode().description
            let security = interface.security().description
            let ch = interface.wlanChannel()
            
            self.variablesQueue.sync {
                if authState == .authorized {
                    if let usableSSID {
                        if usableSSID != self._usage.wifiDetails.ssid {
                            self._usage.wifiDetails.reset()
                        }
                        self._usage.wifiDetails.ssid = usableSSID
                    }
                    if let bssid {
                        self._usage.wifiDetails.bssid = bssid
                    }
                } else {
                    self._usage.wifiDetails.ssid = nil
                    self._usage.wifiDetails.bssid = nil
                }
                if let countryCode {
                    self._usage.wifiDetails.countryCode = countryCode
                }
                self._usage.wifiDetails.RSSI = rssi
                self._usage.wifiDetails.noise = noise
                self._usage.wifiDetails.standard = standard
                self._usage.wifiDetails.mode = mode
                self._usage.wifiDetails.security = security
                if let ch {
                    self._usage.wifiDetails.channel = ch.description
                    self._usage.wifiDetails.channelBand = ch.channelBand.description
                    self._usage.wifiDetails.channelWidth = ch.channelWidth.description
                    self._usage.wifiDetails.channelNumber = ch.channelNumber.description
                }
            }
        }
    }
    
    private func observeWiFiLocationAuthorization() {
        if self.locationManager == nil {
            let manager = CLLocationManager()
            self.locationManager = manager
            manager.delegate = self
        }
        if let manager = self.locationManager {
            self.locationManagerDidChangeAuthorization(manager)
        }
    }
    
    public func requestWiFiLocationAuthorization() {
        DispatchQueue.main.async { [weak self] in
            guard let self, self.active,
                  self.wifiClient.interfaces()?.contains(where: { $0.interfaceName == self.interfaceID }) == true else { return }
            self.observeWiFiLocationAuthorization()
            guard let manager = self.locationManager else { return }
            switch manager.authorizationStatus {
            case .notDetermined:
                manager.requestWhenInUseAuthorization()
            case .denied, .restricted:
                self.openWiFiLocationSettings()
            default:
                break
            }
        }
    }
    
    private func openWiFiLocationSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_LocationServices") {
            NSWorkspace.shared.open(url)
        }
    }
    
    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        let authorization: WiFiLocationAuthorization
        switch manager.authorizationStatus {
        case .notDetermined: authorization = .notDetermined
        case .authorizedAlways, .authorizedWhenInUse: authorization = .authorized
        default: authorization = .denied
        }
        self.detailsQueue.async { [weak self] in
            guard let self, self.active else { return }
            let changed = self.variablesQueue.sync { () -> Bool in
                guard self._usage.wifiLocationAuthorization != authorization else { return false }
                self._usage.wifiLocationAuthorization = authorization
                return true
            }
            guard changed else { return }
            self.resetWiFiDetails()
            self.getWiFiDetails()
            self.callback(self.usage)
        }
    }
    
    private func resetWiFiDetails() {
        self.variablesQueue.sync {
            self._usage.wifiDetails.reset()
        }
    }
    
    private func getPublicIP() {
        guard self.publicIPState else { return }
        
        struct Addr_s: Decodable {
            let ipv4: String?
            let ipv6: String?
            let country: String?
        }
        
        DispatchQueue.global(qos: .userInitiated).async {
            let response = syncShell("curl -s -4 https://ip.mac-stats.com")
            if !response.isEmpty, let data = response.data(using: .utf8),
               let addr = try? JSONDecoder().decode(Addr_s.self, from: data) {
                if let ip = addr.ipv4, self.isIPv4(ip) {
                    self.usage.raddr.v4 = ip
                }
                if let countryCode = addr.country {
                    self.usage.raddr.countryCode = countryCode
                }
            }
        }
        DispatchQueue.global(qos: .userInitiated).async {
            let response = syncShell("curl -s -6 https://ip.mac-stats.com")
            if !response.isEmpty, let data = response.data(using: .utf8),
               let addr = try? JSONDecoder().decode(Addr_s.self, from: data) {
                if let ip = addr.ipv6, !self.isIPv4(ip) {
                    self.usage.raddr.v6 = ip
                }
                if let countryCode = addr.country {
                    self.usage.raddr.countryCode = countryCode
                }
            }
        }
    }
    
    private func getBytesInfo(_ interfaceID: String) -> Bandwidth? {
        let index = if_nametoindex(interfaceID)
        guard index != 0 else { return nil }
        
        var mib: [Int32] = [CTL_NET, PF_ROUTE, 0, 0, NET_RT_IFLIST2, Int32(index)]
        var size: size_t = 0
        guard sysctl(&mib, u_int(mib.count), nil, &size, nil, 0) == 0, size > 0 else { return nil }
        if self.sysctlBuffer.count < size {
            self.sysctlBuffer = [UInt8](repeating: 0, count: size)
        }
        guard sysctl(&mib, u_int(mib.count), &self.sysctlBuffer, &size, nil, 0) == 0 else { return nil }
        
        return self.sysctlBuffer.withUnsafeBytes { src -> Bandwidth? in
            guard let base = src.baseAddress else { return nil }
            var offset = 0
            while offset + MemoryLayout<if_msghdr>.size <= size {
                var header = if_msghdr()
                _ = memcpy(&header, base.advanced(by: offset), MemoryLayout<if_msghdr>.size)
                guard header.ifm_msglen > 0 else { return nil }
                
                if Int32(header.ifm_type) == RTM_IFINFO2, offset + MemoryLayout<if_msghdr2>.size <= size {
                    var header2 = if_msghdr2()
                    _ = memcpy(&header2, base.advanced(by: offset), MemoryLayout<if_msghdr2>.size)
                    if UInt32(header2.ifm_index) == index {
                        return Bandwidth(
                            upload: Int64(clamping: header2.ifm_data.ifi_obytes),
                            download: Int64(clamping: header2.ifm_data.ifi_ibytes)
                        )
                    }
                }
                
                offset += Int(header.ifm_msglen)
            }
            return nil
        }
    }
    
    private func isIPv4(_ ip: String) -> Bool {
        let arr = ip.split(separator: ".").compactMap{ Int($0) }
        return arr.count == 4 && arr.filter{ $0 >= 0 && $0 < 256}.count == 4
    }
    
    @objc func refreshPublicIP() {
        self.usage.raddr.v4 = nil
        self.usage.raddr.v6 = nil
        
        DispatchQueue.global(qos: .background).async {
            self.getPublicIP()
        }
    }
    
    private func nextUsageReset(after date: Date) -> Date? {
        let cal = Calendar.current
        switch self.usageResetInterval {
        case .oncePerDay:
            return cal.date(byAdding: .day, value: 1, to: cal.startOfDay(for: date))
        case .oncePerWeek:
            guard let start = cal.dateInterval(of: .weekOfYear, for: date)?.start else { return nil }
            return cal.date(byAdding: .weekOfYear, value: 1, to: start)
        case .oncePerMonth:
            guard let start = cal.dateInterval(of: .month, for: date)?.start else { return nil }
            return cal.date(byAdding: .month, value: 1, to: start)
        default:
            return nil
        }
    }
    
    private func checkUsageReset() {
        switch self.usageResetInterval {
        case .oncePerDay, .oncePerWeek, .oncePerMonth: break
        default: return
        }
        
        guard let next = self.nextUsageResetDate else {
            self.nextUsageResetDate = self.nextUsageReset(after: Date())
            return
        }
        
        if Date().timeIntervalSinceReferenceDate >= next.timeIntervalSinceReferenceDate {
            self.resetTotalNetworkUsage()
        }
    }
    
    @objc func resetTotalNetworkUsage() {
        if self.reader == "interface" {
            self.releaseNettop()
        }
        let date = Date()
        let usage = self.variablesQueue.sync {
            self._usage.total = Bandwidth()
            self._usage.lastReset = date
            return self._usage
        }
        self.save(usage)
        self.nextUsageResetDate = self.nextUsageReset(after: date)
    }
    
    private func startListeningForWifiEvents() {
        guard !self.listeningForWifiEvents else { return }
        do {
            try self.wifiClient.startMonitoringEvent(with: .ssidDidChange)
            self.listeningForWifiEvents = true
        } catch let err as NSError {
            error("failed to start monitoring Wi-Fi events: \(err.localizedDescription)")
        }
    }
    
    private func stopListeningForWifiEvents() {
        guard self.listeningForWifiEvents else { return }
        do {
            try self.wifiClient.stopMonitoringEvent(with: .ssidDidChange)
            self.listeningForWifiEvents = false
        } catch let err as NSError {
            error("failed to stop monitoring Wi-Fi events: \(err.localizedDescription)")
        }
    }
    
    public func ssidDidChangeForWiFiInterface(withName interfaceName: String) {
        guard interfaceName == self.interfaceID else { return }
        self.resetWiFiDetails()
        self.getWiFiDetails()
    }
    
    private func isUsableSSID(_ ssid: String?) -> Bool {
        guard let ssid else { return false }
        return !ssid.isEmpty && ssid != "<redacted>"
    }
    
    private func ethernetTransmitRate(from mediaSubType: String) -> Double? {
        let components = mediaSubType.lowercased().components(separatedBy: "base")
        guard components.count == 2, !components[1].isEmpty else { return nil }
        
        let gigabits = components[0].hasSuffix("g")
        let value = gigabits ? String(components[0].dropLast()) : components[0]
        guard let rate = Double(value), rate.isFinite, rate > 0 else { return nil }
        
        return rate * (gigabits ? 1_000 : 1)
    }
}

// Persistent PTY-streamed `nettop -P -d -L 0 -s <interval> -n -t external -J bytes_in,bytes_out`.
//
// Why a raw PTY?
// 1. Passing `/dev/null` as stdin causes `/usr/bin/nettop` to spin at >100% CPU on EOF; keeping stdin attached to
//    an open PTY slave blocks cleanly at ~1 ms/s.
// 2. Passing a Pipe as stdout disables libc line buffering (`isatty == 0`), delaying samples for 10+ seconds because
//    `nettop` does not `fflush`; a PTY slave (`isatty == 1`) flushes each line immediately on every interval.
//
// In idle (`captureProcesses == false`), the streaming byte parser sums `bytes_in` and `bytes_out` directly from
// raw UTF-8 bytes into monotonic cumulative totals with zero String/Array/Dictionary allocations per sample.
internal final class NettopStream {
    static let shared = NettopStream()
    
    struct UsageSnapshot {
        let seq: UInt64
        let uptime: TimeInterval
        let cumulativeDownload: Int64
        let cumulativeUpload: Int64
    }
    
    struct ProcessEntry {
        let pid: Int
        let name: String
        var cumulativeDownload: Int64
        var cumulativeUpload: Int64
        var lastFrameDownload: Int64
        var lastFrameUpload: Int64
        var lastSeenSeq: UInt64
    }
    
    struct ProcessSnapshot {
        let processSeq: UInt64
        let uptime: TimeInterval
        let frameDuration: TimeInterval
        let hasDelta: Bool
        let entries: [ProcessEntry]
    }
    
    private struct ConsumerConfig {
        var interval: Int
        var captureProcesses: Bool
    }
    
    private let queue = DispatchQueue(label: "eu.exelban.Stats.NettopStream", qos: .utility)
    private let stateLock = NSLock()
    
    // Serialized on `queue`
    private var consumers: [String: ConsumerConfig] = [:]
    private var captureProcesses: Bool = false
    private var runningInterval: Int = 1
    private var pid: pid_t = -1
    private var readSource: DispatchSourceRead?
    private var restartWorkItem: DispatchWorkItem?
    private var restartBackoff: TimeInterval = 1.0
    private var processStartedAt: TimeInterval = 0
    private var suspendedForSleep: Bool = false
    
    // Streaming parser buffers (reused across samples, zero per-tick allocation in idle)
    private var readScratch = [UInt8](repeating: 0, count: 8192)
    private var lineBuffer: [UInt8] = []
    private var inFrame: Bool = false
    private var capturingCurrentFrame: Bool = false
    private var hasBaseline: Bool = false
    private var frameDownload: Int64 = 0
    private var frameUpload: Int64 = 0
    private var pendingSeq: UInt64 = 0
    private var lastFrameUptime: TimeInterval = 0
    private var processEntries: [Int: ProcessEntry] = [:]
    
    // Published state (protected by `stateLock`)
    private var publishedSeq: UInt64 = 0
    private var publishedUptime: TimeInterval = 0
    private var publishedDownload: Int64 = 0
    private var publishedUpload: Int64 = 0
    private var publishedProcessSeq: UInt64 = 0
    private var publishedProcessUptime: TimeInterval = 0
    private var publishedProcessDuration: TimeInterval = 1.0
    private var publishedProcessHasDelta: Bool = false
    private var publishedProcesses: [ProcessEntry] = []
    private var hasOpenFrame: Bool = false
    private var openFrameLastByteUptime: TimeInterval = 0
    
    private var observers: [NSObjectProtocol] = []
    private static let quietFlushDelay: TimeInterval = 0.03
    private static let maxLineLength: Int = 65_536
    
    internal init(observeSystemEvents: Bool = true) {
        self.lineBuffer.reserveCapacity(4096)
        guard observeSystemEvents else { return }
        
        let wsCenter = NSWorkspace.shared.notificationCenter
        self.observers.append(wsCenter.addObserver(
            forName: NSWorkspace.willSleepNotification,
            object: nil,
            queue: nil
        ) { [weak self] _ in
            self?.handleWillSleep()
        })
        self.observers.append(wsCenter.addObserver(
            forName: NSWorkspace.didWakeNotification,
            object: nil,
            queue: nil
        ) { [weak self] _ in
            self?.handleDidWake()
        })
        self.observers.append(NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification,
            object: nil,
            queue: nil
        ) { [weak self] _ in
            self?.stopAll()
        })
    }
    
    deinit {
        let wsCenter = NSWorkspace.shared.notificationCenter
        for obs in self.observers {
            wsCenter.removeObserver(obs)
            NotificationCenter.default.removeObserver(obs)
        }
        self.observers.removeAll()
        self.stopProcessLocked()
    }
    
    func acquire(_ consumer: String, interval: Int, captureProcesses: Bool) {
        let clampedInterval = max(1, interval)
        self.queue.sync {
            self.consumers[consumer] = ConsumerConfig(interval: clampedInterval, captureProcesses: captureProcesses)
            self.reconcileLocked()
        }
    }
    
    func release(_ consumer: String) {
        self.queue.sync {
            guard self.consumers.removeValue(forKey: consumer) != nil else { return }
            self.reconcileLocked()
        }
    }
    
    func stopAll() {
        self.queue.sync {
            self.consumers.removeAll()
            self.captureProcesses = false
            self.stopProcessLocked()
            self.clearProcessStateLocked()
        }
    }
    
    func usageSnapshot() -> UsageSnapshot? {
        self.flushIfQuietIfNeeded()
        self.stateLock.lock()
        defer { self.stateLock.unlock() }
        guard self.publishedSeq > 0 else { return nil }
        return UsageSnapshot(
            seq: self.publishedSeq,
            uptime: self.publishedUptime,
            cumulativeDownload: self.publishedDownload,
            cumulativeUpload: self.publishedUpload
        )
    }
    
    func processSnapshot() -> ProcessSnapshot? {
        self.flushIfQuietIfNeeded()
        self.stateLock.lock()
        defer { self.stateLock.unlock() }
        guard self.publishedProcessSeq > 0 else { return nil }
        return ProcessSnapshot(
            processSeq: self.publishedProcessSeq,
            uptime: self.publishedProcessUptime,
            frameDuration: self.publishedProcessDuration,
            hasDelta: self.publishedProcessHasDelta,
            entries: self.publishedProcesses
        )
    }
    
    private func flushIfQuietIfNeeded() {
        let now = ProcessInfo.processInfo.systemUptime
        self.stateLock.lock()
        let shouldFlush = self.hasOpenFrame && (now - self.openFrameLastByteUptime >= Self.quietFlushDelay)
        self.stateLock.unlock()
        guard shouldFlush else { return }
        self.queue.sync {
            let current = ProcessInfo.processInfo.systemUptime
            if self.inFrame && (current - self.openFrameLastByteUptime >= Self.quietFlushDelay) {
                self.commitFrameLocked(now: current)
            }
        }
    }
    
    private func handleWillSleep() {
        self.queue.async {
            self.suspendedForSleep = true
            self.stopProcessLocked()
        }
    }
    
    private func handleDidWake() {
        self.queue.async {
            self.suspendedForSleep = false
            self.restartBackoff = 1.0
            self.reconcileLocked()
        }
    }
    
    private func reconcileLocked() {
        if self.consumers.isEmpty {
            self.captureProcesses = false
            self.stopProcessLocked()
            self.clearProcessStateLocked()
            return
        }
        
        let desiredCapture = self.consumers.values.contains(where: { $0.captureProcesses })
        let desiredInterval = self.consumers.values.map(\.interval).min() ?? 1
        
        if self.captureProcesses != desiredCapture {
            self.captureProcesses = desiredCapture
            if !desiredCapture {
                self.clearProcessStateLocked()
            }
        }
        
        guard !self.suspendedForSleep else { return }
        
        if self.pid > 0 && self.runningInterval == desiredInterval {
            return
        }
        
        self.stopProcessLocked()
        self.startProcessLocked(interval: desiredInterval)
    }
    
    private func clearProcessStateLocked() {
        self.processEntries.removeAll(keepingCapacity: false)
        self.capturingCurrentFrame = false
        self.stateLock.lock()
        self.publishedProcesses = []
        self.publishedProcessSeq = 0
        self.publishedProcessHasDelta = false
        self.stateLock.unlock()
    }
    
    private func startProcessLocked(interval: Int) {
        self.restartWorkItem?.cancel()
        self.restartWorkItem = nil
        
        var master: Int32 = -1
        var slave: Int32 = -1
        guard openpty(&master, &slave, nil, nil, nil) == 0 else {
            self.scheduleRestartLocked()
            return
        }
        
        _ = fcntl(master, F_SETFD, FD_CLOEXEC)
        _ = fcntl(slave, F_SETFD, FD_CLOEXEC)
        let masterFlags = fcntl(master, F_GETFL)
        if masterFlags >= 0 {
            _ = fcntl(master, F_SETFL, masterFlags | O_NONBLOCK)
        }
        
        var term = termios()
        if tcgetattr(slave, &term) == 0 {
            term.c_lflag &= ~UInt(ECHO)
            term.c_oflag &= ~UInt(ONLCR)
            _ = tcsetattr(slave, TCSANOW, &term)
        }
        
        var devNull = open("/dev/null", O_WRONLY | O_CLOEXEC)
        master = Self.moveAboveStdio(master)
        slave = Self.moveAboveStdio(slave)
        if devNull >= 0 {
            devNull = Self.moveAboveStdio(devNull)
        }
        
        let args = [
            "/usr/bin/nettop",
            "-P", "-d", "-L", "0",
            "-s", "\(interval)",
            "-n", "-t", "external",
            "-J", "bytes_in,bytes_out"
        ]
        let cArgs: [UnsafeMutablePointer<CChar>?] = args.map { $0.withCString { strdup($0) } } + [nil]
        let cEnv: [UnsafeMutablePointer<CChar>?] = ["LC_ALL=en_US.UTF-8"].map { $0.withCString { strdup($0) } } + [nil]
        
        let childPid: pid_t = "/usr/bin/nettop".withCString { pathPtr in
            cArgs.withUnsafeBufferPointer { argvBuf in
                cEnv.withUnsafeBufferPointer { envpBuf in
                    guard let argvBase = argvBuf.baseAddress else { return -1 }
                    return stats_spawn_pty(pathPtr, argvBase, envpBuf.baseAddress, master, slave, devNull)
                }
            }
        }
        
        for ptr in cArgs { free(ptr) }
        for ptr in cEnv { free(ptr) }
        close(slave)
        if devNull >= 0 {
            close(devNull)
        }
        
        guard childPid > 0 else {
            close(master)
            self.scheduleRestartLocked()
            return
        }
        
        self.pid = childPid
        self.runningInterval = interval
        self.processStartedAt = ProcessInfo.processInfo.systemUptime
        self.lineBuffer.removeAll(keepingCapacity: true)
        self.inFrame = false
        self.capturingCurrentFrame = false
        self.hasBaseline = false
        self.frameDownload = 0
        self.frameUpload = 0
        self.lastFrameUptime = 0
        
        let masterFD = master
        let source = DispatchSource.makeReadSource(fileDescriptor: masterFD, queue: self.queue)
        source.setEventHandler { [weak self] in
            self?.handleReadableLocked(fd: masterFD, source: source)
        }
        source.setCancelHandler {
            close(masterFD)
        }
        self.readSource = source
        source.resume()
    }
    
    private static func moveAboveStdio(_ fd: Int32) -> Int32 {
        guard fd >= 0 && fd <= STDERR_FILENO else { return fd }
        let moved = fcntl(fd, F_DUPFD_CLOEXEC, STDERR_FILENO + 1)
        guard moved >= 0 else { return fd }
        close(fd)
        return moved
    }
    
    private func stopProcessLocked() {
        self.restartWorkItem?.cancel()
        self.restartWorkItem = nil
        
        // Terminate and reap child BEFORE cancelling `readSource` (which closes masterFD)
        // so `nettop` never observes stdin EOF before dying.
        let childPid = self.pid
        if childPid > 0 {
            self.pid = -1
            Self.terminateAndReap(childPid)
        }
        
        if let source = self.readSource {
            self.readSource = nil
            source.cancel()
        }
        
        self.lineBuffer.removeAll(keepingCapacity: true)
        self.inFrame = false
        self.capturingCurrentFrame = false
        self.hasBaseline = false
        self.frameDownload = 0
        self.frameUpload = 0
        self.lastFrameUptime = 0
        self.stateLock.lock()
        self.hasOpenFrame = false
        self.stateLock.unlock()
    }
    
    private static func terminateAndReap(_ pid: pid_t) {
        var status: Int32 = 0
        let firstCheck = waitpid(pid, &status, WNOHANG)
        if firstCheck == pid || (firstCheck < 0 && errno == ECHILD) {
            return
        }
        
        _ = kill(pid, SIGTERM)
        // nettop normally exits within <2 ms on SIGTERM; wait up to 200 ms before SIGKILL.
        for _ in 0..<40 {
            let waited = waitpid(pid, &status, WNOHANG)
            if waited == pid || (waited < 0 && errno == ECHILD) {
                return
            }
            usleep(5_000)
        }
        
        _ = kill(pid, SIGKILL)
        while true {
            let waited = waitpid(pid, &status, 0)
            if waited == pid || (waited < 0 && errno != EINTR) {
                return
            }
        }
    }
    
    private func handleReadableLocked(fd: Int32, source: DispatchSourceRead) {
        guard self.readSource === source else { return }
        
        var gotBytes = false
        var eof = false
        
        while true {
            let n = self.readScratch.withUnsafeMutableBytes { buf -> ssize_t in
                guard let base = buf.baseAddress else { return -1 }
                return Darwin.read(fd, base, buf.count)
            }
            if n > 0 {
                gotBytes = true
                self.readScratch.withUnsafeBufferPointer { buf in
                    guard let base = buf.baseAddress else { return }
                    self.consumeBytesLocked(base, count: Int(n))
                }
            } else if n == 0 {
                eof = true
                break
            } else {
                let err = errno
                if err == EINTR { continue }
                if err == EAGAIN || err == EWOULDBLOCK { break }
                eof = true
                break
            }
        }
        
        let now = ProcessInfo.processInfo.systemUptime
        if gotBytes {
            self.stateLock.lock()
            self.hasOpenFrame = self.inFrame
            self.openFrameLastByteUptime = now
            self.stateLock.unlock()
        }
        
        if eof {
            if self.inFrame {
                self.commitFrameLocked(now: now)
            }
            self.stopProcessLocked()
            if !self.consumers.isEmpty && !self.suspendedForSleep {
                self.scheduleRestartLocked()
            }
        }
    }
    
    private func scheduleRestartLocked() {
        guard !self.consumers.isEmpty, !self.suspendedForSleep, self.restartWorkItem == nil else { return }
        let delay = self.restartBackoff
        self.restartBackoff = min(self.restartBackoff * 2.0, 30.0)
        
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.restartWorkItem = nil
            self.reconcileLocked()
        }
        self.restartWorkItem = work
        self.queue.asyncAfter(deadline: .now() + delay, execute: work)
    }
    
    // Internal entry point for deterministic unit testing of the streaming byte parser.
    internal func feedTestBytes(_ bytes: UnsafePointer<UInt8>, count: Int, now: TimeInterval, captureProcesses: Bool? = nil) {
        self.queue.sync {
            if let captureProcesses {
                self.captureProcesses = captureProcesses
            }
            self.consumeBytesLocked(bytes, count: count)
            self.stateLock.lock()
            self.hasOpenFrame = self.inFrame
            self.openFrameLastByteUptime = now
            self.stateLock.unlock()
        }
    }
    
    internal func flushTestFrame(now: TimeInterval) {
        self.queue.sync {
            if self.inFrame {
                self.commitFrameLocked(now: now)
            }
        }
    }
    
    private func consumeBytesLocked(_ ptr: UnsafePointer<UInt8>, count: Int) {
        var lineStart = 0
        var i = 0
        while i < count {
            if ptr[i] == 0x0A { // '\n'
                let segLen = i - lineStart
                if self.lineBuffer.isEmpty {
                    self.parseLineLocked(ptr.advanced(by: lineStart), count: segLen)
                } else {
                    if self.lineBuffer.count + segLen <= Self.maxLineLength {
                        self.lineBuffer.append(contentsOf: UnsafeBufferPointer(start: ptr.advanced(by: lineStart), count: segLen))
                        let bufCount = self.lineBuffer.count
                        self.lineBuffer.withUnsafeBufferPointer { buf in
                            if let base = buf.baseAddress {
                                self.parseLineLocked(base, count: bufCount)
                            }
                        }
                    }
                    self.lineBuffer.removeAll(keepingCapacity: true)
                }
                lineStart = i + 1
            }
            i += 1
        }
        
        let remainder = count - lineStart
        if remainder > 0 {
            if self.lineBuffer.count + remainder <= Self.maxLineLength {
                self.lineBuffer.append(contentsOf: UnsafeBufferPointer(start: ptr.advanced(by: lineStart), count: remainder))
            } else {
                self.lineBuffer.removeAll(keepingCapacity: true)
            }
        }
    }
    
    private func parseLineLocked(_ ptr: UnsafePointer<UInt8>, count: Int) {
        var len = count
        if len > 0 && ptr[len - 1] == 0x0D { // '\r'
            len -= 1
        }
        guard len > 0 else { return }
        
        if Self.isHeaderLine(ptr, count: len) {
            if self.inFrame {
                self.commitFrameLocked(now: ProcessInfo.processInfo.systemUptime)
            }
            self.inFrame = true
            self.capturingCurrentFrame = self.captureProcesses
            self.frameDownload = 0
            self.frameUpload = 0
            self.pendingSeq = self.publishedSeq &+ 1
            return
        }
        
        guard self.inFrame else { return }
        
        guard let row = Self.parseDataLine(ptr, count: len, parsePid: self.capturingCurrentFrame) else { return }
        
        if self.hasBaseline {
            self.frameDownload &+= row.bytesIn
            self.frameUpload &+= row.bytesOut
        }
        
        guard self.capturingCurrentFrame else { return }
        
        let seq = self.pendingSeq
        let deltaIn = self.hasBaseline ? row.bytesIn : 0
        let deltaOut = self.hasBaseline ? row.bytesOut : 0
        
        if var existing = self.processEntries[row.pid] {
            existing.cumulativeDownload &+= deltaIn
            existing.cumulativeUpload &+= deltaOut
            existing.lastFrameDownload = deltaIn
            existing.lastFrameUpload = deltaOut
            existing.lastSeenSeq = seq
            self.processEntries[row.pid] = existing
        } else {
            let rawName: String
            if row.nameEnd > 0 {
                rawName = String(decoding: UnsafeBufferPointer(start: ptr, count: row.nameEnd), as: UTF8.self)
            } else {
                rawName = "\(row.pid)"
            }
            self.processEntries[row.pid] = ProcessEntry(
                pid: row.pid,
                name: rawName,
                cumulativeDownload: deltaIn,
                cumulativeUpload: deltaOut,
                lastFrameDownload: deltaIn,
                lastFrameUpload: deltaOut,
                lastSeenSeq: seq
            )
        }
    }
    
    private func commitFrameLocked(now: TimeInterval) {
        self.inFrame = false
        let wasBaseline = self.hasBaseline
        self.hasBaseline = true
        
        let frameDuration = self.lastFrameUptime > 0 ? max(0.1, now - self.lastFrameUptime) : Double(self.runningInterval)
        self.lastFrameUptime = now
        
        let nextSeq = self.pendingSeq
        let addedDown = wasBaseline ? self.frameDownload : 0
        let addedUp = wasBaseline ? self.frameUpload : 0
        
        var processList: [ProcessEntry]? = nil
        if self.capturingCurrentFrame {
            if !self.processEntries.isEmpty {
                self.processEntries = self.processEntries.filter { $0.value.lastSeenSeq == nextSeq }
            }
            processList = Array(self.processEntries.values)
        }
        self.capturingCurrentFrame = false
        
        self.stateLock.lock()
        self.publishedSeq = nextSeq
        self.publishedUptime = now
        self.publishedDownload &+= addedDown
        self.publishedUpload &+= addedUp
        self.hasOpenFrame = false
        if let processList {
            self.publishedProcessSeq = nextSeq
            self.publishedProcessUptime = now
            self.publishedProcessDuration = frameDuration
            self.publishedProcessHasDelta = wasBaseline
            self.publishedProcesses = processList
        }
        self.stateLock.unlock()
        
        if self.processStartedAt > 0 && now - self.processStartedAt > 10 {
            self.restartBackoff = 1.0
        }
    }
    
    // Header line is `,bytes_in,bytes_out,` (starts with ",bytes_in").
    @inline(__always)
    internal static func isHeaderLine(_ ptr: UnsafePointer<UInt8>, count: Int) -> Bool {
        guard count >= 9, ptr[0] == 0x2C else { return false }
        return ptr[1] == 0x62 && ptr[2] == 0x79 && ptr[3] == 0x74 && ptr[4] == 0x65
            && ptr[5] == 0x73 && ptr[6] == 0x5F && ptr[7] == 0x69 && ptr[8] == 0x6E
    }
    
    // Parses `<name>.<pid>,<bytes_in>,<bytes_out>,` scanning backwards so commas and dots inside
    // `<name>` are handled accurately with zero allocations.
    @inline(__always)
    internal static func parseDataLine(
        _ ptr: UnsafePointer<UInt8>,
        count: Int,
        parsePid: Bool
    ) -> (bytesIn: Int64, bytesOut: Int64, pid: Int, nameEnd: Int)? {
        var end = count
        while end > 0 && (ptr[end - 1] == 0x0D || ptr[end - 1] == 0x20) {
            end -= 1
        }
        if end > 0 && ptr[end - 1] == 0x2C { // trailing ','
            end -= 1
        }
        guard end > 0 else { return nil }
        
        var comma2 = end - 1
        while comma2 >= 0 && ptr[comma2] != 0x2C {
            comma2 -= 1
        }
        guard comma2 > 0 else { return nil }
        guard let bytesOut = Self.parseNonNegativeInt64(ptr, start: comma2 + 1, end: end) else { return nil }
        
        var comma1 = comma2 - 1
        while comma1 >= 0 && ptr[comma1] != 0x2C {
            comma1 -= 1
        }
        guard comma1 > 0 else { return nil }
        guard let bytesIn = Self.parseNonNegativeInt64(ptr, start: comma1 + 1, end: comma2) else { return nil }
        
        guard parsePid else {
            return (bytesIn, bytesOut, 0, 0)
        }
        
        var dot = comma1 - 1
        while dot >= 0 && ptr[dot] != 0x2E {
            dot -= 1
        }
        if dot >= 0, let parsedPid = Self.parseNonNegativeInt64(ptr, start: dot + 1, end: comma1) {
            return (bytesIn, bytesOut, Int(clamping: parsedPid), dot)
        }
        return (bytesIn, bytesOut, 0, comma1)
    }
    
    @inline(__always)
    private static func parseNonNegativeInt64(_ ptr: UnsafePointer<UInt8>, start: Int, end: Int) -> Int64? {
        guard start < end else { return nil }
        var i = start
        if ptr[i] == 0x2D { // clamp negative delta defensively to 0
            i += 1
            guard i < end else { return nil }
            while i < end {
                let b = ptr[i]
                guard b >= 0x30 && b <= 0x39 else { return nil }
                i += 1
            }
            return 0
        }
        var value: Int64 = 0
        while i < end {
            let b = ptr[i]
            guard b >= 0x30 && b <= 0x39 else { return nil }
            let digit = Int64(b - 0x30)
            let (mul, overflow1) = value.multipliedReportingOverflow(by: 10)
            let (sum, overflow2) = mul.addingReportingOverflow(digit)
            value = (overflow1 || overflow2) ? Int64.max : sum
            i += 1
        }
        return value
    }
}

public class ProcessReader: Reader<[Network_Process]> {
    private let title: String = "Network"
    private let readLock = NSLock()
    private let streamLock = NSLock()
    private var usingStream: Bool = false
    private var streamInterval: Int = 1
    
    private struct PreviousSample {
        let seq: UInt64
        let uptime: TimeInterval
        let byPid: [Int: (download: Int64, upload: Int64, time: Date)]
    }
    private var previous: PreviousSample?
    // Cached display names by PID (including negative NSRunningApplication lookups); cleared on pause/stop.
    private var names: [Int: String] = [:]
    
    private var numberOfProcesses: Int {
        get {
            return Store.shared.int(key: "\(self.title)_processes", defaultValue: 8)
        }
    }
    
    public override func setup() {
        self.popup = true
        self.preview = true
    }
    
    public override func start() {
        super.start()
        guard self.active, self.numberOfProcesses != 0 else { return }
        self.acquireStreamIfNeeded()
    }
    
    public override func pause() {
        super.pause()
        self.releaseStream()
    }
    
    public override func stop() {
        super.stop()
        self.releaseStream()
    }
    
    public override func terminate() {
        self.releaseStream()
    }
    
    private func acquireStreamIfNeeded() {
        let desiredInterval = max(1, Int((self.interval ?? Double(self.defaultInterval)).rounded()))
        self.streamLock.lock()
        let needAcquire = !self.usingStream || self.streamInterval != desiredInterval
        if needAcquire {
            self.usingStream = true
            self.streamInterval = desiredInterval
        }
        self.streamLock.unlock()
        if needAcquire {
            NettopStream.shared.acquire("process", interval: desiredInterval, captureProcesses: true)
        }
    }
    
    private func releaseStream() {
        self.streamLock.lock()
        let wasUsing = self.usingStream
        self.usingStream = false
        self.streamLock.unlock()
        if wasUsing {
            NettopStream.shared.release("process")
        }
        self.readLock.lock()
        self.previous = nil
        self.names.removeAll(keepingCapacity: false)
        self.readLock.unlock()
    }
    
    public override func read() {
        guard self.active else { return }
        guard self.readLock.try() else { return }
        defer { self.readLock.unlock() }
        
        let limit = self.numberOfProcesses
        guard limit != 0 else {
            self.previous = nil
            self.streamLock.lock()
            let wasUsing = self.usingStream
            self.usingStream = false
            self.streamLock.unlock()
            if wasUsing {
                NettopStream.shared.release("process")
            }
            self.callback([])
            return
        }
        
        self.acquireStreamIfNeeded()
        
        let interval = self.interval ?? Double(self.defaultInterval)
        guard let snapshot = NettopStream.shared.processSnapshot() else { return }
        if let previous = self.previous, previous.seq == snapshot.processSeq { return }
        
        let date = Date()
        let idleTime = Date(timeIntervalSince1970: 0)
        
        if self.names.count > 256 {
            self.names.removeAll(keepingCapacity: true)
        }
        
        var nextByPid: [Int: (download: Int64, upload: Int64, time: Date)] = [:]
        nextByPid.reserveCapacity(snapshot.entries.count)
        
        let elapsed: TimeInterval
        let usePrevious: PreviousSample?
        if let prev = self.previous {
            let dt = snapshot.uptime - prev.uptime
            if dt > 0 && dt <= interval * 5 {
                elapsed = dt
                usePrevious = prev
            } else {
                elapsed = snapshot.frameDuration
                usePrevious = nil
            }
        } else {
            elapsed = snapshot.frameDuration
            usePrevious = nil
        }
        
        if usePrevious == nil && !snapshot.hasDelta {
            for entry in snapshot.entries {
                nextByPid[entry.pid] = (entry.cumulativeDownload, entry.cumulativeUpload, idleTime)
            }
            self.previous = PreviousSample(seq: snapshot.processSeq, uptime: snapshot.uptime, byPid: nextByPid)
            self.callback([])
            return
        }
        
        var processes: [Network_Process] = []
        processes.reserveCapacity(snapshot.entries.count)
        
        for entry in snapshot.entries {
            let downloadBytes: Int64
            let uploadBytes: Int64
            let time: Date
            
            if let prev = usePrevious?.byPid[entry.pid] {
                downloadBytes = max(0, entry.cumulativeDownload - prev.download)
                uploadBytes = max(0, entry.cumulativeUpload - prev.upload)
                time = (downloadBytes == 0 && uploadBytes == 0) ? prev.time : date
            } else if usePrevious != nil {
                // Newly appeared PID since previous snapshot; cumulative counts only include post-baseline deltas.
                downloadBytes = max(0, entry.cumulativeDownload)
                uploadBytes = max(0, entry.cumulativeUpload)
                time = (downloadBytes == 0 && uploadBytes == 0) ? idleTime : date
            } else {
                // First popup frame on an already-running NettopStream: show the latest frame's deltas immediately.
                downloadBytes = max(0, entry.lastFrameDownload)
                uploadBytes = max(0, entry.lastFrameUpload)
                time = (downloadBytes == 0 && uploadBytes == 0) ? idleTime : date
            }
            
            nextByPid[entry.pid] = (entry.cumulativeDownload, entry.cumulativeUpload, time)
            let displayName = self.resolveProcessName(pid: entry.pid, fallback: entry.name)
            
            processes.append(Network_Process(
                pid: entry.pid,
                name: displayName,
                time: time,
                download: self.rate(downloadBytes, elapsed: elapsed),
                upload: self.rate(uploadBytes, elapsed: elapsed)
            ))
        }
        
        self.previous = PreviousSample(seq: snapshot.processSeq, uptime: snapshot.uptime, byPid: nextByPid)
        
        processes.sort {
            let firstMax = max($0.download, $0.upload)
            let secondMax = max($1.download, $1.upload)
            let firstMin = min($0.download, $0.upload)
            let secondMin = min($1.download, $1.upload)
            
            if firstMax == secondMax && firstMin == secondMin { // download and upload values are the same, sort by time
                return $0.time < $1.time
            } else if firstMax == secondMax && firstMin != secondMin { // max values are the same, min not. Sort by min values
                return firstMin < secondMin
            }
            return firstMax < secondMax // max values are not the same, sort by max value
        }
        
        self.callback(Array(processes.suffix(limit).reversed()))
    }
    
    private func resolveProcessName(pid: Int, fallback: String) -> String {
        if let cached = self.names[pid] {
            return cached
        }
        var resolved = fallback
        if pid > 0 {
            // `proc_name` succeeds only for processes inspectable by our UID (fast syscall, no IPC).
            // If it fails, the PID is a root/system daemon and cannot be an NSRunningApplication in this session.
            var buffer = [CChar](repeating: 0, count: Int(MAXCOMLEN) * 2 + 1)
            if proc_name(pid_t(pid), &buffer, UInt32(buffer.count)) > 0 {
                let procName = String(cString: buffer)
                if let appName = NSRunningApplication(processIdentifier: pid_t(pid))?.localizedName, !appName.isEmpty {
                    resolved = appName
                } else if !procName.isEmpty {
                    resolved = procName
                }
            }
        }
        if resolved.isEmpty {
            resolved = "\(pid)"
        }
        self.names[pid] = resolved
        return resolved
    }
    
    private func rate(_ bytes: Int64, elapsed: TimeInterval) -> Int {
        guard bytes > 0, elapsed > 0 else { return 0 }
        let rate = Double(bytes) / elapsed
        return rate >= Double(Int.max) ? Int.max : Int(rate)
    }
}

// inspired by https://github.com/samiyr/SwiftyPing
internal class ConnectivityReader: Reader<Network_Connectivity> {
    private let ioQueue = DispatchQueue(label: "eu.exelban.ConnectivityReaderIO", qos: .utility)
    
    private let identifier = UInt16.random(in: 0..<UInt16.max)
    private let fingerprint: UUID = UUID()
    private var requestPacket: [UInt8] = []
    private var rxBuffer = [UInt8](repeating: 0, count: 256)
    
    private var ICMPHost: String {
        Store.shared.string(key: "Network_ICMPHost", defaultValue: "1.1.1.1")
    }
    private var HTTPHost: String {
        Store.shared.string(key: "Network_HTTPHost", defaultValue: "https://google.com")
    }
    
    public enum ConnectivityMode: String {
        case icmp
        case http
    }
    
    private var connectivityMode: ConnectivityMode {
        ConnectivityMode(rawValue: Store.shared.string(key: "Network_connectivityMode", defaultValue: "icmp")) ?? .icmp
    }
    
    private let timeout: TimeInterval = 5
    
    // All mutable ping/socket state is serialized on `ioQueue`.
    private var lastHost: String = ""
    private var resolvedAddr: sockaddr_in? = nil
    private var socketFD: Int32 = -1
    private var readSource: DispatchSourceRead? = nil
    private var timeoutWork: DispatchWorkItem? = nil
    private var isPinging: Bool = false
    private var pingStartNs: UInt64 = 0
    private var hasPublished: Bool = false
    
    private var status: Bool? = nil
    private var latency: Double? = nil
    private var previousLatency: Double? = nil
    private var jitter: Double? = nil
    private var wrapper: Network_Connectivity = Network_Connectivity(status: false)
    
    private struct ICMPHeader {
        var type: UInt8
        var code: UInt8
        var checksum: UInt16
        var identifier: UInt16
        var sequenceNumber: UInt16
        var payload: uuid_t
    }
    
    override func setup() {
        self.setInterval(Store.shared.int(key: "Network_updateICMPInterval", defaultValue: 1))
        self.requestPacket = self.buildRequestPacket()
    }
    
    deinit {
        self.closeConnLocked()
    }
    
    override func pause() {
        super.pause()
        self.closeConn()
    }
    
    override func stop() {
        super.stop()
        self.closeConn()
    }
    
    override func terminate() {
        self.closeConn()
    }
    
    override func read() {
        guard self.active else { return }
        let mode = self.connectivityMode
        if mode == .http {
            let host = self.HTTPHost.trimmingCharacters(in: .whitespacesAndNewlines)
            self.ioQueue.async { [weak self] in
                guard let self, self.active else { return }
                if self.socketFD >= 0 {
                    self.closeConnLocked()
                }
                guard !host.isEmpty else { return }
                self.httpCheckLocked(host: host)
                self.publishIfAvailableLocked()
            }
        } else {
            let host = self.ICMPHost.trimmingCharacters(in: .whitespacesAndNewlines)
            self.ioQueue.async { [weak self] in
                guard let self, self.active else { return }
                guard !host.isEmpty else {
                    if self.socketFD >= 0 {
                        self.closeConnLocked()
                    }
                    return
                }
                self.icmpCheckLocked(host: host)
                self.publishIfAvailableLocked()
            }
        }
    }
    
    private func publishIfAvailableLocked() {
        guard let v = self.status else { return }
        self.wrapper.status = v
        if let l = self.latency {
            self.wrapper.latency = l
        }
        if let j = self.jitter {
            self.wrapper.jitter = j
        }
        self.hasPublished = true
        self.callback(self.wrapper)
    }
    
    private func httpCheckLocked(host: String) {
        guard !self.isPinging else { return }
        self.isPinging = true
        
        let urlString = host.hasPrefix("http://") || host.hasPrefix("https://") ? host : "https://\(host)"
        guard let url = URL(string: urlString) else {
            self.status = false
            self.isPinging = false
            return
        }
        
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: self.timeout)
        request.httpMethod = "HEAD"
        
        let startNs = DispatchTime.now().uptimeNanoseconds
        let task = URLSession.shared.dataTask(with: request) { [weak self] _, response, error in
            guard let self else { return }
            let elapsed = Double(DispatchTime.now().uptimeNanoseconds - startNs) / 1_000_000
            self.ioQueue.async {
                self.recordSampleLocked(elapsedMs: elapsed, ok: (response as? HTTPURLResponse).map { (200...399).contains($0.statusCode) && error == nil } ?? false)
            }
        }
        task.resume()
    }
    
    private func icmpCheckLocked(host: String) {
        if self.lastHost != host {
            self.lastHost = host
            self.resolvedAddr = Self.resolveIPv4(host)
            self.status = nil
            self.latency = nil
            self.previousLatency = nil
            self.jitter = nil
            self.hasPublished = false
        } else if self.resolvedAddr == nil {
            self.resolvedAddr = Self.resolveIPv4(host)
        }
        if self.socketFD < 0 {
            self.openConnLocked()
        }
        guard !self.isPinging, self.active, self.socketFD >= 0, var addr = self.resolvedAddr, !self.requestPacket.isEmpty else { return }
        
        self.isPinging = true
        self.pingStartNs = DispatchTime.now().uptimeNanoseconds
        
        self.timeoutWork?.cancel()
        let timeoutItem = DispatchWorkItem { [weak self] in
            guard let self, self.isPinging else { return }
            self.timeoutWork = nil
            self.status = false
            self.isPinging = false
            if !self.hasPublished {
                self.publishIfAvailableLocked()
            }
        }
        self.timeoutWork = timeoutItem
        self.ioQueue.asyncAfter(deadline: .now() + self.timeout, execute: timeoutItem)
        
        let fd = self.socketFD
        let sent = self.requestPacket.withUnsafeBytes { raw -> ssize_t in
            guard let base = raw.baseAddress else { return -1 }
            return withUnsafePointer(to: &addr) { addrPtr in
                addrPtr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                    sendto(fd, base, raw.count, 0, sa, socklen_t(MemoryLayout<sockaddr_in>.size))
                }
            }
        }
        if sent < 0 {
            self.timeoutWork?.cancel()
            self.timeoutWork = nil
            self.status = false
            self.isPinging = false
        }
    }
    
    private func handleReadableLocked(fd: Int32, source: DispatchSourceRead) {
        guard self.readSource === source else { return }
        while true {
            let n = self.rxBuffer.withUnsafeMutableBytes { buf -> ssize_t in
                guard let base = buf.baseAddress else { return -1 }
                return recv(fd, base, buf.count, 0)
            }
            if n <= 0 {
                if n < 0 && errno == EINTR { continue }
                break
            }
            let valid = self.rxBuffer.withUnsafeBytes { raw -> Bool in
                self.validateResponse(UnsafeRawBufferPointer(rebasing: raw[0..<Int(n)]))
            }
            if valid && self.isPinging {
                let elapsed = Double(DispatchTime.now().uptimeNanoseconds - self.pingStartNs) / 1_000_000
                self.recordSampleLocked(elapsedMs: elapsed, ok: true)
            }
        }
    }
    
    private func recordSampleLocked(elapsedMs: Double, ok: Bool) {
        self.timeoutWork?.cancel()
        self.timeoutWork = nil
        
        self.latency = elapsedMs
        if let prev = self.previousLatency {
            let d = abs(elapsedMs - prev)
            if let currentJitter = self.jitter {
                self.jitter = currentJitter + (d - currentJitter) / 16.0
            } else {
                self.jitter = d
            }
        }
        self.previousLatency = elapsedMs
        self.status = ok
        self.isPinging = false
        
        if !self.hasPublished && self.active {
            self.publishIfAvailableLocked()
        }
    }
    
    // MARK: - helpers
    
    private func buildRequestPacket() -> [UInt8] {
        var header = ICMPHeader(
            type: 8,
            code: 0,
            checksum: 0,
            identifier: CFSwapInt16HostToBig(self.identifier),
            sequenceNumber: CFSwapInt16HostToBig(0),
            payload: self.fingerprint.uuid
        )
        withUnsafeBytes(of: header) { raw in
            header.checksum = Self.internetChecksum(raw)
        }
        var packet = [UInt8](repeating: 0, count: MemoryLayout<ICMPHeader>.size)
        withUnsafeBytes(of: &header) { src in
            packet.withUnsafeMutableBytes { dst in
                dst.copyMemory(from: src)
            }
        }
        return packet
    }
    
    private func validateResponse(_ packet: UnsafeRawBufferPointer) -> Bool {
        let minIPSize = 20
        let icmpSize = MemoryLayout<ICMPHeader>.size
        guard packet.count >= minIPSize + icmpSize else { return false }
        let versionAndIHL = packet[0]
        guard (versionAndIHL & 0xF0) == 0x40, packet[9] == UInt8(IPPROTO_ICMP) else { return false }
        let headerOffset = Int(versionAndIHL & 0x0F) * 4
        guard headerOffset >= minIPSize, packet.count >= headerOffset + icmpSize else { return false }
        
        var icmpHeader = ICMPHeader(type: 0, code: 0, checksum: 0, identifier: 0, sequenceNumber: 0, payload: self.fingerprint.uuid)
        guard let base = packet.baseAddress else { return false }
        _ = memcpy(&icmpHeader, base.advanced(by: headerOffset), icmpSize)
        
        guard icmpHeader.type == 0, icmpHeader.code == 0 else { return false }
        guard UUID(uuid: icmpHeader.payload) == self.fingerprint else { return false }
        
        let icmpSlice = UnsafeRawBufferPointer(rebasing: packet[headerOffset..<packet.count])
        return Self.internetChecksum(icmpSlice) == 0
    }
    
    @inline(__always)
    private static func internetChecksum(_ bytes: UnsafeRawBufferPointer) -> UInt16 {
        var sum: UInt32 = 0
        var i = 0
        while i + 1 < bytes.count {
            let word = UInt16(bytes[i]) | (UInt16(bytes[i + 1]) << 8)
            sum &+= UInt32(word)
            i += 2
        }
        if i < bytes.count {
            sum &+= UInt32(bytes[i])
        }
        while (sum >> 16) != 0 {
            sum = (sum & 0xFFFF) &+ (sum >> 16)
        }
        return ~UInt16(sum & 0xFFFF)
    }
    
    private func openConnLocked() {
        let fd = socket(AF_INET, SOCK_DGRAM, IPPROTO_ICMP)
        guard fd >= 0 else { return }
        _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
        let flags = fcntl(fd, F_GETFL)
        if flags >= 0 {
            _ = fcntl(fd, F_SETFL, flags | O_NONBLOCK)
        }
        var nosigpipe: Int32 = 1
        _ = setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &nosigpipe, socklen_t(MemoryLayout<Int32>.size))
        
        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: self.ioQueue)
        source.setEventHandler { [weak self] in
            self?.handleReadableLocked(fd: fd, source: source)
        }
        source.setCancelHandler {
            close(fd)
        }
        self.socketFD = fd
        self.readSource = source
        source.resume()
    }
    
    private func closeConn() {
        self.ioQueue.sync {
            self.closeConnLocked()
        }
    }
    
    private func closeConnLocked() {
        self.timeoutWork?.cancel()
        self.timeoutWork = nil
        self.isPinging = false
        self.hasPublished = false
        self.status = nil
        self.latency = nil
        self.previousLatency = nil
        self.jitter = nil
        if let source = self.readSource {
            self.readSource = nil
            self.socketFD = -1
            source.cancel()
        } else if self.socketFD >= 0 {
            close(self.socketFD)
            self.socketFD = -1
        }
    }
    
    private static func resolveIPv4(_ host: String) -> sockaddr_in? {
        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        if host.withCString({ inet_pton(AF_INET, $0, &addr.sin_addr) }) == 1 {
            return addr
        }
        
        var hints = addrinfo()
        hints.ai_family = AF_INET
        hints.ai_socktype = SOCK_DGRAM
        var res: UnsafeMutablePointer<addrinfo>? = nil
        guard host.withCString({ getaddrinfo($0, nil, &hints, &res) }) == 0, let first = res else {
            return nil
        }
        defer { freeaddrinfo(first) }
        
        var ptr: UnsafeMutablePointer<addrinfo>? = first
        while let current = ptr {
            if current.pointee.ai_family == AF_INET,
               let sa = current.pointee.ai_addr,
               Int(current.pointee.ai_addrlen) >= MemoryLayout<sockaddr_in>.size {
                var resolved = sockaddr_in()
                _ = memcpy(&resolved, sa, MemoryLayout<sockaddr_in>.size)
                return resolved
            }
            ptr = current.pointee.ai_next
        }
        return nil
    }
}
