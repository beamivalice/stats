//
//  readers.swift
//  Disk
//
//  Created by Serhiy Mytrovtsiy on 07/05/2020.
//  Using Swift 5.0.
//  Running on macOS 10.15.
//
//  Copyright © 2020 Serhiy Mytrovtsiy. All rights reserved.
//

import Cocoa
import Kit
import IOKit.storage
import CoreServices

let kIONVMeSMARTUserClientTypeID = CFUUIDGetConstantUUIDWithBytes(nil,
                                                                  0xAA, 0x0F, 0xA6, 0xF9,
                                                                  0xC2, 0xD6, 0x45, 0x7F,
                                                                  0xB1, 0x0B, 0x59, 0xA1,
                                                                  0x32, 0x53, 0x29, 0x2F
)
let kIONVMeSMARTInterfaceID = CFUUIDGetConstantUUIDWithBytes(nil,
                                                             0xCC, 0xD1, 0xDB, 0x19,
                                                             0xFD, 0x9A, 0x4D, 0xAF,
                                                             0xBF, 0x95, 0x12, 0x45,
                                                             0x4B, 0x23, 0x0A, 0xB6
)
let kIOCFPlugInInterfaceID = CFUUIDGetConstantUUIDWithBytes(nil,
                                                            0xC2, 0x44, 0xE8, 0x58,
                                                            0x10, 0x9C, 0x11, 0xD4,
                                                            0x91, 0xD4, 0x00, 0x50,
                                                            0xE4, 0xC6, 0x42, 0x6F
)
let kIOATASMARTUserClientTypeID = CFUUIDGetConstantUUIDWithBytes(nil,
                                                                 0x24, 0x51, 0x4B, 0x7A,
                                                                 0x28, 0x04, 0x11, 0xD6,
                                                                 0x8A, 0x02, 0x00, 0x30,
                                                                 0x65, 0x70, 0x48, 0x66
)
let kIOATASMARTInterfaceID = CFUUIDGetConstantUUIDWithBytes(nil,
                                                            0x08, 0xAB, 0xE2, 0x1C,
                                                            0x20, 0xD4, 0x11, 0xD6,
                                                            0x8D, 0xF6, 0x00, 0x03,
                                                            0x93, 0x5A, 0x76, 0xB2
)

// Volume discovery (mounted volume enumeration, a DiskArbitration session, a description per disk and an
// IORegistry walk) only changes when volumes come and go. Readers redo it when this generation moves
// (mount, unmount, rename, wake) or after a safety interval, and otherwise reuse what they found.
internal final class VolumeWatcher {
    static let shared = VolumeWatcher()
    static let refreshInterval: TimeInterval = 60
    
    private let lock = NSLock()
    private var _generation: Int = 0
    var generation: Int {
        self.lock.lock()
        defer { self.lock.unlock() }
        return self._generation
    }
    
    private init() {
        let center = NSWorkspace.shared.notificationCenter
        let names = [NSWorkspace.didMountNotification, NSWorkspace.didUnmountNotification, NSWorkspace.didRenameVolumeNotification, NSWorkspace.didWakeNotification]
        for name in names {
            center.addObserver(forName: name, object: nil, queue: nil) { [weak self] _ in
                self?.bump()
            }
        }
    }
    
    private func bump() {
        self.lock.lock()
        self._generation &+= 1
        self.lock.unlock()
    }
}

private struct DiscoveryStamp: Equatable {
    let generation: Int
    let removable: Bool
    let at: TimeInterval
    
    static func now(removable: Bool) -> DiscoveryStamp {
        DiscoveryStamp(generation: VolumeWatcher.shared.generation, removable: removable, at: ProcessInfo.processInfo.systemUptime)
    }
    
    func isCurrent(removable: Bool) -> Bool {
        self.generation == VolumeWatcher.shared.generation && self.removable == removable &&
            ProcessInfo.processInfo.systemUptime - self.at < VolumeWatcher.refreshInterval
    }
}

internal class CapacityReader: Reader<Disks> {
    internal var list: Disks = Disks()
    
    private var purgableSpace: [URL: (Date, Int64)] = [:]
    private var discovered: DiscoveryStamp?
    
    public override func read() {
        let keys: [URLResourceKey] = [.volumeNameKey]
        let removableState = Store.shared.bool(key: "Disk_removable", defaultValue: false)
        
        if let discovered = self.discovered, discovered.isCurrent(removable: removableState) {
            for (idx, d) in self.list.array.enumerated() {
                if let path = d.path {
                    self.list.updateFreeSize(idx, newValue: self.diskSpaceInBytes(path, fileSystem: d.fileSystem).free)
                }
            }
            self.callback(self.list)
            return
        }
        let stamp = DiscoveryStamp.now(removable: removableState)
        guard let paths = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: keys, options: [.skipHiddenVolumes]) else {
            return
        }
        
        guard let session = DASessionCreate(kCFAllocatorDefault) else {
            error("cannot create main DASessionCreate()", log: self.log)
            return
        }
        
        var active: [String] = []
        for url in paths {
            if url.pathComponents.count == 1 || (url.pathComponents.count > 1 && url.pathComponents[1] == "Volumes") {
                if let disk = DADiskCreateFromVolumePath(kCFAllocatorDefault, session, url as CFURL) {
                    if let diskName = DADiskGetBSDName(disk) {
                        let BSDName: String = String(cString: diskName)
                        active.append(BSDName)
                        
                        if let d = self.list.first(where: { $0.BSDName == BSDName}), let idx = self.list.index(where: { $0.BSDName == BSDName}) {
                            if d.removable && !removableState {
                                if let path = d.path { self.purgableSpace.removeValue(forKey: path) }
                                self.list.remove(at: idx)
                                continue
                            }
                            
                            if driveIdentityChanged(d, url, disk) {
                                if let path = d.path { self.purgableSpace.removeValue(forKey: path) }
                                self.list.remove(at: idx)
                            } else {
                                if let path = d.path {
                                    self.list.updateFreeSize(idx, newValue: self.diskSpaceInBytes(path, fileSystem: d.fileSystem).free)
                                }
                                continue
                            }
                        }
                        
                        if var d = driveDetails(disk, removableState: removableState) {
                            if let path = d.path {
                                let space = self.diskSpaceInBytes(path, fileSystem: d.fileSystem)
                                d.free = space.free
                                d.size = space.total
                            }
                            guard d.size != 0 else {
                                continue
                            }
                            self.list.append(d)
                            self.list.sort()
                        }
                    }
                }
            }
        }
        
        active.difference(from: self.list.map{ $0.BSDName }).forEach { (BSDName: String) in
            if let idx = self.list.index(where: { $0.BSDName == BSDName }) {
                let d = self.list.array[idx]
                if let path = d.path { self.purgableSpace.removeValue(forKey: path) }
                self.list.remove(at: idx)
            }
        }
        
        self.discovered = stamp
        self.callback(self.list)
    }
    private func diskSpaceInBytes(_ path: URL, fileSystem: String) -> (total: Int64, free: Int64) {
        var path = path
        path.removeAllCachedResourceValues()
        
        var stat = statfs()
        if statfs(path.path, &stat) == 0 {
            let total = Int64(stat.f_blocks) * Int64(stat.f_bsize)
            let available = Int64(stat.f_bavail) * Int64(stat.f_bsize)
            let used = total - available
            
            var purgeable: Int64 = 0
            if fileSystem == "apfs" {
                if let pair = self.purgableSpace[path], Date().timeIntervalSince(pair.0) <= 60 {
                    purgeable = pair.1
                } else {
                    let value = CSDiskSpaceGetRecoveryEstimate(path as NSURL)
                    if used > 0 && value <= UInt64(used) {
                        purgeable = Int64(value)
                    }
                    self.purgableSpace[path] = (Date(), purgeable)
                }
            }
            
            return (total, available + purgeable)
        }
        
        var total: Int64 = 0
        var free: Int64 = 0
        
        do {
            let systemAttributes = try FileManager.default.attributesOfFileSystem(forPath: path.path)
            total = (systemAttributes[FileAttributeKey.systemSize] as? NSNumber)?.int64Value ?? 0
            free = (systemAttributes[FileAttributeKey.systemFreeSize] as? NSNumber)?.int64Value ?? 0
        } catch let err {
            error("error retrieving disk space: \(err.localizedDescription)", log: self.log)
        }
        
        do {
            let values = try path.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
            if let capacity = values.volumeAvailableCapacityForImportantUsage, capacity != 0 {
                free = capacity
            }
        } catch let err {
            error("error retrieving free space: \(err.localizedDescription)", log: self.log)
        }
        
        return (total, free)
    }
}

internal class ActivityReader: Reader<Disks> {
    private var list: Disks = Disks()
    private let readLock = NSLock()
    private var samples: [UInt64: (read: UInt64?, write: UInt64?, time: UInt64)] = [:]
    
    // drives found by the last discovery, with their retained block storage driver (nil when none resolved)
    private var drives: [(drive: drive, driver: io_registry_entry_t?, id: UInt64)] = []
    private var discovered: DiscoveryStamp?
    
    private func releaseDrives() {
        self.drives.forEach { if let driver = $0.driver { IOObjectRelease(driver) } }
        self.drives = []
        self.discovered = nil
    }
    
    override func setup() {
        self.setInterval(1)
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(self.reset), name: NSWorkspace.didWakeNotification, object: nil)
    }
    
    deinit {
        NSWorkspace.shared.notificationCenter.removeObserver(self)
        self.drives.forEach { if let driver = $0.driver { IOObjectRelease(driver) } }
    }
    
    public override func pause() {
        super.pause()
        self.reset()
    }
    
    public override func stop() {
        super.stop()
        self.reset()
    }
    
    @objc private func reset() {
        self.readLock.lock()
        defer { self.readLock.unlock() }
        self.samples.removeAll()
        self.releaseDrives()
    }
    
    private func measure(_ driver: io_registry_entry_t, id: UInt64) -> stats {
        let property = IORegistryEntryCreateCFProperty(driver, kIOBlockStorageDriverStatisticsKey as CFString, kCFAllocatorDefault, 0)
        let counters = property?.takeRetainedValue() as? NSDictionary
        let time = DispatchTime.now().uptimeNanoseconds
        let previous = self.samples[id]
        let elapsed = previous.map { time > $0.time ? Double(time - $0.time) / 1_000_000_000 : 0 } ?? 0
        
        let read = ActivityReader.activity(counters?.object(forKey: kIOBlockStorageDriverStatisticsBytesReadKey), previous: previous?.read, elapsed: elapsed)
        let write = ActivityReader.activity(counters?.object(forKey: kIOBlockStorageDriverStatisticsBytesWrittenKey), previous: previous?.write, elapsed: elapsed)
        self.samples[id] = (read.bytes, write.bytes, time)
        return stats(read: read.rate, write: write.rate, readBytes: Int64(clamping: read.bytes ?? 0), writeBytes: Int64(clamping: write.bytes ?? 0))
    }
    
    public override func read() {
        self.readLock.lock()
        defer { self.readLock.unlock() }
        
        let removableState = Store.shared.bool(key: "Disk_removable", defaultValue: false)
        if let discovered = self.discovered, discovered.isCurrent(removable: removableState) {
            let list = Disks()
            var values: [UInt64: stats] = [:]
            for entry in self.drives {
                var d = entry.drive
                if let driver = entry.driver {
                    if let value = values[entry.id] {
                        d.activity = value
                    } else {
                        d.activity = self.measure(driver, id: entry.id)
                        values[entry.id] = d.activity
                    }
                }
                list.append(d)
            }
            list.sort()
            self.samples = self.samples.filter { values[$0.key] != nil }
            self.list = list
            self.callback(list)
            return
        }
        self.releaseDrives()
        let stamp = DiscoveryStamp.now(removable: removableState)
        
        let keys: [URLResourceKey] = [.volumeNameKey]
        guard let paths = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: keys),
              let session = DASessionCreate(kCFAllocatorDefault) else {
            self.samples.removeAll()
            
            let list = Disks()
            
            for var d in self.list.array {
                d.activity = stats()
                list.append(d)
            }
            
            self.list = list
            self.callback(list)
            return
        }
        
        let list = Disks()
        var values: [UInt64: stats] = [:]
        for url in paths {
            if url.pathComponents.count == 1 || (url.pathComponents.count > 1 && url.pathComponents[1] == "Volumes") {
                guard let disk = DADiskCreateFromVolumePath(kCFAllocatorDefault, session, url as CFURL) else {
                    if var d = self.list.first(where: { $0.path == url }), !d.removable || removableState {
                        d.activity = stats()
                        list.append(d)
                        self.drives.append((d, nil, 0))
                    }
                    continue
                }
                guard var d = driveDetails(disk, removableState: removableState) else { continue }
                var cachedDriver: io_registry_entry_t?
                var cachedID: UInt64 = 0
                defer {
                    list.append(d)
                    var cached = d
                    cached.activity = stats()
                    self.drives.append((cached, cachedDriver, cachedID))
                }
                
                let media = DADiskCopyIOMedia(disk)
                guard media != 0 else { continue }
                defer { IOObjectRelease(media) }
                guard let driver = getDeviceIOParent(media) else { continue }
                defer { IOObjectRelease(driver) }
                var id: UInt64 = 0
                guard IORegistryEntryGetRegistryEntryID(driver, &id) == KERN_SUCCESS else { continue }
                IOObjectRetain(driver)
                cachedDriver = driver
                cachedID = id
                
                if let value = values[id] {
                    d.activity = value
                    continue
                }
                
                d.activity = self.measure(driver, id: id)
                values[id] = d.activity
            }
        }
        
        list.sort()
        self.samples = self.samples.filter { values[$0.key] != nil }
        self.list = list
        self.discovered = stamp
        self.callback(list)
    }
    
    internal static func activity(_ value: Any?, previous: UInt64?, elapsed: Double) -> (bytes: UInt64?, rate: Int64) {
        guard let number = value as? NSNumber, CFGetTypeID(number) == CFNumberGetTypeID(),
              ["c", "s", "i", "l", "q", "C", "S", "I", "L", "Q"].contains(String(cString: number.objCType)),
              let bytes = UInt64(number.stringValue) else {
            return (nil, 0)
        }
        guard let previous, bytes >= previous, elapsed > 0, elapsed.isFinite else {
            return (bytes, 0)
        }
        
        let rate = Double(bytes - previous) / elapsed
        return (bytes, rate >= Double(Int64.max) ? Int64.max : Int64(rate))
    }
}

// Returns a retained driver only when all ancestor branches resolve to one driver.
internal func getDeviceIOParent(_ media: io_registry_entry_t) -> io_registry_entry_t? {
    IOObjectRetain(media)
    
    var entries = [media]
    defer { entries.forEach { IOObjectRelease($0) } }
    var visited: Set<UInt64> = []
    var driver: io_registry_entry_t?
    var index = 0
    
    while index < entries.count {
        let entry = entries[index]
        index += 1
        var id: UInt64 = 0
        guard IORegistryEntryGetRegistryEntryID(entry, &id) == KERN_SUCCESS else { return nil }
        guard visited.insert(id).inserted else { continue }
        guard visited.count <= 256 else { return nil }
        
        if IOObjectConformsTo(entry, kIOBlockStorageDriverClass) != 0 {
            guard driver == nil else { return nil }
            driver = entry
            continue
        }
        
        var iterator: io_iterator_t = 0
        guard IORegistryEntryGetParentIterator(entry, kIOServicePlane, &iterator) == KERN_SUCCESS else { return nil }
        defer { IOObjectRelease(iterator) }
        var parent = IOIteratorNext(iterator)
        while parent != 0 {
            entries.append(parent)
            parent = IOIteratorNext(iterator)
        }
        guard IOIteratorIsValid(iterator) != 0 else { return nil }
    }
    
    guard let driver else { return nil }
    IOObjectRetain(driver)
    return driver
}

private func driveIdentityChanged(_ d: drive, _ url: URL, _ disk: DADisk) -> Bool {
    if d.path?.path != url.path {
        return true
    }
    if let description = DADiskCopyDescription(disk) as? [String: AnyObject],
       let kind = description[kDADiskDescriptionVolumeKindKey as String] as? String,
       kind != d.fileSystem {
        return true
    }
    return false
}

private func driveDetails(_ disk: DADisk, removableState: Bool) -> drive? {
    var d: drive = drive()
    
    if let bsdName = DADiskGetBSDName(disk) {
        d.BSDName = String(cString: bsdName)
    }
    
    if let diskDescription = DADiskCopyDescription(disk) {
        if let dict = diskDescription as? [String: AnyObject] {
            if let removable = dict[kDADiskDescriptionMediaRemovableKey as String] as? Bool {
                if removable {
                    if !removableState {
                        return nil
                    }
                    d.removable = true
                }
            }
            
            if let mediaUUID = dict[kDADiskDescriptionMediaUUIDKey as String], CFGetTypeID(mediaUUID) == CFUUIDGetTypeID() {
                d.uuid = CFUUIDCreateString(kCFAllocatorDefault, (mediaUUID as! CFUUID)) as String
            }
            if let mediaName = dict[kDADiskDescriptionVolumeNameKey as String] as? String {
                d.mediaName = mediaName
                if d.mediaName == "Recovery" {
                    return nil
                }
            }
            if d.mediaName.isEmpty {
                if let mediaName = dict[kDADiskDescriptionMediaNameKey as String] as? String {
                    d.mediaName = mediaName
                    if d.mediaName == "Recovery" {
                        return nil
                    }
                }
            }
            if let deviceModel = dict[kDADiskDescriptionDeviceModelKey as String] as? String {
                d.model = deviceModel.trimmingCharacters(in: .whitespacesAndNewlines)
            }
            if let deviceProtocol = dict[kDADiskDescriptionDeviceProtocolKey as String] as? String {
                d.connectionType = deviceProtocol
            }
            if let volumePath = dict[kDADiskDescriptionVolumePathKey as String] {
                if let url = volumePath as? NSURL {
                    d.path = url as URL
                    
                    if let components = url.pathComponents {
                        d.root = components.count == 1
                        
                        if components.count > 1 && components[1] == "Volumes" {
                            if let name: String = url.lastPathComponent, !name.isEmpty {
                                d.mediaName = name
                            }
                        }
                    }
                }
            }
            if let volumeKind = dict[kDADiskDescriptionVolumeKindKey as String] as? String {
                d.fileSystem = volumeKind
            }
            if let writable = dict[kDADiskDescriptionMediaWritableKey as String] as? Bool {
                d.writable = writable
            }
            if let encrypted = dict[kDADiskDescriptionMediaEncryptedKey as String] as? Bool {
                d.encrypted = encrypted
            }
        }
    }
    
    if d.path == nil {
        return nil
    }
    if d.uuid.isEmpty || d.uuid == "00000000-0000-0000-0000-000000000000" {
        d.uuid = d.BSDName
    }
    
    return d
}

struct io {
    var read: Int
    var write: Int
}

public class ProcessReader: Reader<[Disk_process]> {
    private let queue = DispatchQueue(label: "eu.exelban.Disk.processReader")
    
    private var _list: [Int32: io] = [:]
    private var list: [Int32: io] {
        get { self.queue.sync { self._list } }
        set { self.queue.sync { self._list = newValue } }
    }
    
    private var numberOfProcesses: Int {
        Store.shared.int(key: "\(ModuleType.disk.stringValue)_processes", defaultValue: 5)
    }
    
    public override func setup() {
        self.popup = true
        self.preview = true
        self.setInterval(1)
    }
    
    public override func read() {
        // ps was spawned only to list pids and names; processes that proc_pid_rusage cannot read (other users)
        // were already skipped, so listing pids directly loses nothing and names are resolved only for the rows shown.
        guard self.numberOfProcesses != 0 else { return }
        var pids = [pid_t](repeating: 0, count: 8192)
        let count = Int(proc_listallpids(&pids, Int32(MemoryLayout<pid_t>.size * pids.count)))
        guard count > 0 else { return }
        
        var snapshot: [Int32: io] = [:]
        let previousList = self.list
        var processes: [(pid: Int, read: Int, write: Int)] = []
        for pid in pids.prefix(min(count, pids.count)) where pid > 0 {
            var usage = rusage_info_current()
            let result = withUnsafeMutablePointer(to: &usage) {
                $0.withMemoryRebound(to: (rusage_info_t?.self), capacity: 1) {
                    proc_pid_rusage(pid, RUSAGE_INFO_CURRENT, $0)
                }
            }
            guard result != -1 else { continue }
            
            let bytesRead = Int(clamping: usage.ri_diskio_bytesread)
            let bytesWritten = Int(clamping: usage.ri_diskio_byteswritten)
            
            if let v = previousList[pid] {
                let read = bytesRead - v.read
                let write = bytesWritten - v.write
                if read != 0 || write != 0 {
                    processes.append((Int(pid), read, write))
                }
            }
            
            snapshot[pid] = io(read: bytesRead, write: bytesWritten)
        }
        self.list = snapshot
        
        processes.sort {
            let firstMax = max($0.read, $0.write)
            let secondMax = max($1.read, $1.write)
            let firstMin = min($0.read, $0.write)
            let secondMin = min($1.read, $1.write)
            
            if firstMax == secondMax && firstMin != secondMin { // max values are the same, min not. Sort by min values
                return firstMin < secondMin
            }
            return firstMax < secondMax // max values are not the same, sort by max value
        }
        
        self.callback(processes.suffix(self.numberOfProcesses).reversed().map { process in
            Disk_process(pid: process.pid, name: ProcessReader.name(pid_t(process.pid)), read: process.read, write: process.write)
        } as [Disk_process])
    }
    
    private static func name(_ pid: pid_t) -> String {
        var buffer = [CChar](repeating: 0, count: Int(MAXCOMLEN) * 2 + 1)
        guard proc_name(pid, &buffer, UInt32(buffer.count)) > 0 else { return "\(pid)" }
        return String(cString: buffer)
    }
}

internal class SMARTReader: Reader<Disks> {
    internal var list: Disks = Disks()
    
    private var SMART: Bool {
        Store.shared.bool(key: "\(ModuleType.disk.stringValue)_SMART", defaultValue: true)
    }
    private var ATASMART: Bool {
        Store.shared.bool(key: "\(ModuleType.disk.stringValue)_ATASMART", defaultValue: false)
    }
    
    private var smartTotals: [String: (read: Int64, written: Int64)] = [:]
    private var smartEnableAttempted: Set<String> = []
    
    override func setup() {
        self.setInterval(Store.shared.int(key: "\(ModuleType.disk.stringValue)_updateSMARTInterval", defaultValue: 30))
    }
    
    public override func read() {
        guard self.SMART else { return }
        
        let keys: [URLResourceKey] = [.volumeNameKey]
        let removableState = Store.shared.bool(key: "Disk_removable", defaultValue: false)
        guard let paths = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: keys, options: [.skipHiddenVolumes]) else {
            return
        }
        
        guard let session = DASessionCreate(kCFAllocatorDefault) else {
            error("cannot create a DASessionCreate()", log: self.log)
            return
        }
        
        var active: [String] = []
        for url in paths {
            if url.pathComponents.count == 1 || (url.pathComponents.count > 1 && url.pathComponents[1] == "Volumes") {
                if let disk = DADiskCreateFromVolumePath(kCFAllocatorDefault, session, url as CFURL) {
                    if let diskName = DADiskGetBSDName(disk) {
                        let BSDName: String = String(cString: diskName)
                        active.append(BSDName)
                        
                        if let d = self.list.first(where: { $0.BSDName == BSDName}), let idx = self.list.index(where: { $0.BSDName == BSDName}) {
                            if d.removable && !removableState {
                                self.list.remove(at: idx)
                                continue
                            }
                            
                            if driveIdentityChanged(d, url, disk) {
                                self.list.remove(at: idx)
                            } else {
                                self.list.updateSMARTData(idx, smart: self.getSMARTDetails(for: BSDName))
                                continue
                            }
                        }
                        
                        if var d = driveDetails(disk, removableState: removableState) {
                            d.smart = self.getSMARTDetails(for: BSDName)
                            self.list.append(d)
                            self.list.sort()
                        }
                    }
                }
            }
        }
        
        active.difference(from: self.list.map{ $0.BSDName }).forEach { (BSDName: String) in
            if let idx = self.list.index(where: { $0.BSDName == BSDName }) {
                self.list.remove(at: idx)
                self.smartTotals.removeValue(forKey: BSDName)
                self.smartEnableAttempted.remove(BSDName)
            }
        }
        
        self.callback(self.list)
    }
    
    private func getSMARTDetails(for BSDName: String) -> smart_t? {
        guard self.SMART else { return nil }
        
        var disk = IOServiceGetMatchingService(kIOMainPortDefault, IOBSDNameMatching(kIOMainPortDefault, 0, BSDName.cString(using: .utf8)))
        guard disk != kIOReturnSuccess else { return nil }
        defer { IOObjectRelease(disk) }
        
        while IOObjectConformsTo(disk, kIOBlockStorageDeviceClass) == 0 {
            var parent: io_registry_entry_t = 0
            let error = IORegistryEntryGetParentEntry(disk, kIOServicePlane, &parent)
            if error != kIOReturnSuccess || parent == kIOReturnSuccess { return nil }
            IOObjectRelease(disk)
            disk = parent
        }
        
        guard IOObjectConformsTo(disk, kIOBlockStorageDeviceClass) > 0 else { return nil }
        
        if let smart = self.getNVMeSMART(for: disk) { return smart }
        if self.ATASMART, let smart = self.getATASMART(for: disk, BSDName: BSDName) { return smart }
        return nil
    }
    
    private func getNVMeSMART(for disk: io_object_t) -> smart_t? {
        guard let raw = IORegistryEntryCreateCFProperty(disk, "NVMe SMART Capable" as CFString, kCFAllocatorDefault, 0),
              let val = raw.takeRetainedValue() as? Bool, val else {
            return nil
        }
        
        var pluginInterface: UnsafeMutablePointer<UnsafeMutablePointer<IOCFPlugInInterface>?>?
        var smartInterface: UnsafeMutablePointer<UnsafeMutablePointer<IONVMeSMARTInterface>?>?
        var score: Int32  = 0
        
        var result = IOCreatePlugInInterfaceForService(disk, kIONVMeSMARTUserClientTypeID, kIOCFPlugInInterfaceID, &pluginInterface, &score)
        guard result == kIOReturnSuccess else { return nil }
        defer {
            if pluginInterface != nil {
                IODestroyPlugInInterface(pluginInterface)
            }
        }
        
        result = withUnsafeMutablePointer(to: &smartInterface) {
            $0.withMemoryRebound(to: Optional<LPVOID>.self, capacity: 1) {
                pluginInterface?.pointee?.pointee.QueryInterface(pluginInterface, CFUUIDGetUUIDBytes(kIONVMeSMARTInterfaceID), $0) ?? KERN_NOT_FOUND
            }
        }
        
        guard result == kIOReturnSuccess else { return nil }
        defer {
            if smartInterface != nil {
                _ = smartInterface?.pointee?.pointee.Release(smartInterface)
            }
        }
        
        guard let smart = smartInterface?.pointee else { return nil }
        var smartData: nvme_smart_log = nvme_smart_log()
        guard smart.pointee.SMARTReadData(smartInterface, &smartData) == kIOReturnSuccess else { return nil }
        
        let temperatures: [UInt8] = [UInt8(smartData.temperature.1), UInt8(smartData.temperature.0)]
        var temperature: UInt16 = 0
        let data = NSData(bytes: temperatures, length: 2)
        data.getBytes(&temperature, length: 2)
        
        let bytesPerDataUnit: Int64 = 512 * 1000
        let (totalRead, readOverflow) = self.extractUInt128(smartData.data_units_read).multipliedReportingOverflow(by: bytesPerDataUnit)
        let (totalWritten, writtenOverflow) = self.extractUInt128(smartData.data_units_written).multipliedReportingOverflow(by: bytesPerDataUnit)
        
        let powerCycles = withUnsafeBytes(of: smartData.power_cycles) { $0.load(as: UInt32.self) }
        let powerOnHours = withUnsafeBytes(of: smartData.power_on_hours) { $0.load(as: UInt32.self) }
        let unsafeShutdowns = withUnsafeBytes(of: smartData.unsafe_shutdowns) { $0.load(as: UInt32.self) }
        let mediaErrors = withUnsafeBytes(of: smartData.media_errors) { $0.load(as: UInt32.self) }
        
        return smart_t(
            temperature: max(0, Int(UInt16(bigEndian: temperature)) - 273),
            life: max(0, 100 - Int(smartData.percent_used)),
            totalRead: readOverflow ? Int64.max : totalRead,
            totalWritten: writtenOverflow ? Int64.max : totalWritten,
            powerCycles: Int(powerCycles),
            powerOnHours: Int(powerOnHours),
            criticalWarning: Int(smartData.critical_warning),
            availableSpare: Int(smartData.avail_spare),
            spareThreshold: Int(smartData.spare_thresh),
            unsafeShutdowns: Int(unsafeShutdowns),
            mediaErrors: Int64(mediaErrors)
        )
    }
    
    private func getATASMART(for disk: io_object_t, BSDName: String) -> smart_t? {
        guard let raw = IORegistryEntryCreateCFProperty(disk, "SMART Capable" as CFString, kCFAllocatorDefault, 0),
              let val = raw.takeRetainedValue() as? Bool, val else {
            return nil
        }
        
        var pluginInterface: UnsafeMutablePointer<UnsafeMutablePointer<IOCFPlugInInterface>?>?
        var smartInterface: UnsafeMutablePointer<UnsafeMutablePointer<IOATASMARTInterface>?>?
        var score: Int32 = 0
        
        var result = IOCreatePlugInInterfaceForService(disk, kIOATASMARTUserClientTypeID, kIOCFPlugInInterfaceID, &pluginInterface, &score)
        guard result == kIOReturnSuccess else { return nil }
        defer {
            if pluginInterface != nil {
                IODestroyPlugInInterface(pluginInterface)
            }
        }
        
        result = withUnsafeMutablePointer(to: &smartInterface) {
            $0.withMemoryRebound(to: Optional<LPVOID>.self, capacity: 1) {
                pluginInterface?.pointee?.pointee.QueryInterface(pluginInterface, CFUUIDGetUUIDBytes(kIOATASMARTInterfaceID), $0) ?? KERN_NOT_FOUND
            }
        }
        
        guard result == kIOReturnSuccess else { return nil }
        defer {
            if smartInterface != nil {
                _ = smartInterface?.pointee?.pointee.Release(smartInterface)
            }
        }
        
        guard let smart = smartInterface?.pointee else { return nil }
        
        var smartData = ATASMARTData()
        var readResult = smart.pointee.SMARTReadData(smartInterface, &smartData)
        if readResult != kIOReturnSuccess && !self.smartEnableAttempted.contains(BSDName) {
            self.smartEnableAttempted.insert(BSDName)
            _ = smart.pointee.SMARTEnableDisableOperations(smartInterface, true)
            readResult = smart.pointee.SMARTReadData(smartInterface, &smartData)
        }
        guard readResult == kIOReturnSuccess else { return nil }
        
        var attributes: [Int: (current: Int, raw: [UInt8])] = [:]
        withUnsafeBytes(of: &smartData) { buffer in
            for i in 0..<30 {
                let offset = 2 + i * 12
                let id = Int(buffer[offset])
                if id == 0 { continue }
                let current = Int(buffer[offset + 3])
                var rawBytes: [UInt8] = []
                for j in 0..<6 {
                    rawBytes.append(buffer[offset + 5 + j])
                }
                attributes[id] = (current, rawBytes)
            }
        }
        
        func rawValue(_ id: Int, bytes count: Int = 6) -> UInt64? {
            guard let attribute = attributes[id] else { return nil }
            var value: UInt64 = 0
            for i in 0..<min(count, attribute.raw.count) {
                value |= UInt64(attribute.raw[i]) << (8 * i)
            }
            return value
        }
        
        var temperature = 0
        if let temp = rawValue(194, bytes: 1) ?? rawValue(190, bytes: 1) {
            temperature = Int(temp)
        }
        
        var life = 100
        for id in [231, 202, 177, 173, 169, 233] {
            if let attribute = attributes[id] {
                life = min(max(attribute.current, 0), 100)
                break
            }
        }
        
        let bytesPerLBA: Int64 = 512
        
        var deviceRead: Int64?
        var deviceWritten: Int64?
        
        let pageCount = 8
        let logSize = 512 * pageCount
        var logBuffer = [UInt8](repeating: 0, count: logSize)
        let logResult = logBuffer.withUnsafeMutableBytes {
            smart.pointee.SMARTReadLogAtAddress(smartInterface, 0x04, $0.baseAddress, UInt32(logSize))
        }
        if logResult == kIOReturnSuccess {
            func deviceStatistic(page: Int, offset: Int) -> UInt64? {
                let base = page * 512 + offset
                guard base + 8 <= logBuffer.count else { return nil }
                var value: UInt64 = 0
                for i in 0..<8 {
                    value |= UInt64(logBuffer[base + i]) << (8 * i)
                }
                guard (value & (UInt64(1) << 63)) != 0, (value & (UInt64(1) << 62)) != 0 else { return nil }
                return value & 0x0000_FFFF_FFFF_FFFF
            }
            
            if let written = deviceStatistic(page: 1, offset: 0x18) {
                let (bytes, overflow) = Int64(written).multipliedReportingOverflow(by: bytesPerLBA)
                if !overflow {
                    deviceWritten = bytes
                }
            }
            if let read = deviceStatistic(page: 1, offset: 0x28) {
                let (bytes, overflow) = Int64(read).multipliedReportingOverflow(by: bytesPerLBA)
                if !overflow {
                    deviceRead = bytes
                }
            }
            if let used = deviceStatistic(page: 7, offset: 0x08) {
                life = max(0, 100 - Int(used & 0xFF))
            }
        }
        
        if deviceRead != nil || deviceWritten != nil {
            let cached = self.smartTotals[BSDName]
            self.smartTotals[BSDName] = (
                read: deviceRead ?? cached?.read ?? 0,
                written: deviceWritten ?? cached?.written ?? 0
            )
        }
        
        let totalRead = deviceRead ?? self.smartTotals[BSDName]?.read ?? Int64(rawValue(242) ?? 0) * bytesPerLBA
        let totalWritten = deviceWritten ?? self.smartTotals[BSDName]?.written ?? Int64(rawValue(241) ?? 0) * bytesPerLBA
        
        let errorCounts = [rawValue(5), rawValue(197), rawValue(198)].compactMap({ $0 })
        
        return smart_t(
            temperature: temperature,
            life: life,
            totalRead: totalRead,
            totalWritten: totalWritten,
            powerCycles: Int(rawValue(12, bytes: 4) ?? 0),
            powerOnHours: Int(rawValue(9, bytes: 4) ?? 0),
            unsafeShutdowns: rawValue(174, bytes: 4).map({ Int($0) }),
            mediaErrors: errorCounts.isEmpty ? nil : Int64(errorCounts.reduce(0, +))
        )
    }
    
    private func extractUInt128(_ tuple: (UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8)) -> Int64 {
        let byteArray: [UInt8] = [
            tuple.0, tuple.1, tuple.2, tuple.3, tuple.4, tuple.5, tuple.6, tuple.7,
            tuple.8, tuple.9, tuple.10, tuple.11, tuple.12, tuple.13, tuple.14, tuple.15
        ]
        
        let uint64Value = byteArray.prefix(8).withUnsafeBytes { $0.load(as: UInt64.self) }
        let hasHigherBytes = byteArray.suffix(8).contains(where: { $0 != 0 })
        
        if hasHigherBytes || uint64Value > UInt64(Int64.max) {
            return Int64.max
        }
        
        return Int64(uint64Value)
    }
}
