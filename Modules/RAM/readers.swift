//
//  readers.swift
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

internal class UsageReader: Reader<RAM_Usage> {
    public var totalSize: Double = 0
    
    public override func setup() {
        var stats = host_basic_info()
        var count = UInt32(MemoryLayout<host_basic_info_data_t>.size / MemoryLayout<integer_t>.size)
        
        let kerr: kern_return_t = withUnsafeMutablePointer(to: &stats) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_info(machHostPort, HOST_BASIC_INFO, $0, &count)
            }
        }
        
        if kerr == KERN_SUCCESS {
            self.totalSize = Double(stats.max_mem)
            return
        }
        
        self.totalSize = 0
        error("host_info(): \(String(cString: mach_error_string(kerr), encoding: String.Encoding.ascii) ?? "unknown error")", log: self.log)
    }
    
    public override func read() {
        var stats = vm_statistics64()
        var count = UInt32(MemoryLayout<vm_statistics64_data_t>.offset(of: \.swapped_count)! / MemoryLayout<integer_t>.size)
        
        let result: kern_return_t = withUnsafeMutablePointer(to: &stats) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics64(machHostPort, HOST_VM_INFO64, $0, &count)
            }
        }
        
        if result == KERN_SUCCESS {
            let active = Double(stats.active_count) * Double(vm_page_size)
            let speculative = Double(stats.speculative_count) * Double(vm_page_size)
            let inactive = Double(stats.inactive_count) * Double(vm_page_size)
            let wired = Double(stats.wire_count) * Double(vm_page_size)
            let compressed = Double(stats.compressor_page_count) * Double(vm_page_size)
            let purgeable = Double(stats.purgeable_count) * Double(vm_page_size)
            let external = Double(stats.external_page_count) * Double(vm_page_size)
            let swapins = Int64(stats.swapins)
            let swapouts = Int64(stats.swapouts)
            
            let used = active + inactive + speculative + wired + compressed - purgeable - external
            let free = self.totalSize - used
            
            var intSize: size_t = MemoryLayout<uint>.size
            var pressureLevel: Int = 0
            sysctlbyname("kern.memorystatus_vm_pressure_level", &pressureLevel, &intSize, nil, 0)
            
            var pressureValue: RAMPressure
            switch pressureLevel {
            case 2: pressureValue = .warning
            case 4: pressureValue = .critical
            default: pressureValue = .normal
            }
            
            var memoryLevel: Int32 = 0
            var memoryLevelSize = MemoryLayout<Int32>.size
            var pressurePercentage: Int? = nil
            if sysctlbyname("kern.memorystatus_level", &memoryLevel, &memoryLevelSize, nil, 0) == 0,
               memoryLevelSize == MemoryLayout<Int32>.size, (0...100).contains(memoryLevel) {
                pressurePercentage = 100 - Int(memoryLevel)
            }
            
            var stringSize: size_t = MemoryLayout<xsw_usage>.size
            var swap: xsw_usage = xsw_usage()
            sysctlbyname("vm.swapusage", &swap, &stringSize, nil, 0)
            
            self.callback(RAM_Usage(
                total: self.totalSize,
                used: used,
                free: free,
                
                active: active,
                inactive: inactive,
                wired: wired,
                compressed: compressed,
                
                app: used - wired - compressed,
                cache: purgeable + external,
                
                swap: Swap(
                    total: Double(swap.xsu_total),
                    used: Double(swap.xsu_used),
                    free: Double(swap.xsu_avail)
                ),
                pressure: Pressure(level: pressureLevel, value: pressureValue, percentage: pressurePercentage),
                
                swapins: swapins,
                swapouts: swapouts
            ))
            return
        }
        
        error("host_statistics64(): \(String(cString: mach_error_string(result), encoding: String.Encoding.ascii) ?? "unknown error")", log: self.log)
    }
}

public class ProcessReader: Reader<[TopProcess]> {
    private let title: String = "RAM"
    
    private var numberOfProcesses: Int {
        get { Store.shared.int(key: "\(self.title)_processes", defaultValue: 8) }
    }
    
    private var combinedProcesses: Bool{
        get { Store.shared.bool(key: "\(self.title)_combinedProcesses", defaultValue: false) }
    }
    
    private typealias dynGetResponsiblePidFuncType = @convention(c) (CInt) -> CInt
    
    public override func setup() {
        self.popup = true
        self.preview = true
        self.setInterval(Store.shared.int(key: "\(self.title)_updateTopInterval", defaultValue: 1))
    }
    
    // Rows come from the shared ProcessSampler (libproc for the user's processes, a slow `top` stream for root
    // and other users' ones while a popup is open) instead of a `top -l 1` spawn every second (~150 ms CPU each).
    private var names: [Int: String] = [:]
    private let namesLock = NSLock()
    
    public override func read() {
        let limit = self.numberOfProcesses
        guard limit > 0 else { return }
        if self.active && !self.isLocked {
            ProcessSampler.shared.acquire("RAM")
        }
        let samples = ProcessSampler.shared.sample()
        
        if !self.combinedProcesses {
            let rows = samples.sorted { $0.memory > $1.memory }.prefix(limit)
            self.callback(self.named(rows.map { ($0.pid, $0.command, Double($0.memory)) }))
            return
        }
        
        var groups: [Int: (usage: Double, command: String, top: Int64)] = [:]
        for sample in samples {
            let responsible = ProcessReader.getResponsiblePid(sample.pid)
            var group = groups[responsible] ?? (0, sample.command, -1)
            group.usage += Double(sample.memory)
            if sample.memory > group.top {
                group.top = sample.memory
                group.command = sample.command
            }
            groups[responsible] = group
        }
        let rows = groups.sorted { $0.value.usage > $1.value.usage }.prefix(limit)
        self.callback(self.named(rows.map { ($0.key, $0.value.command, $0.value.usage) }))
    }
    
    public override func pause() {
        super.pause()
        ProcessSampler.shared.release("RAM")
    }
    
    public override func stop() {
        super.stop()
        ProcessSampler.shared.release("RAM")
    }
    
    // display names are only resolved for the rows shown, and cached while the pid stays in the list
    private func named(_ rows: [(pid: Int, command: String, usage: Double)]) -> [TopProcess] {
        self.namesLock.lock()
        defer { self.namesLock.unlock() }
        var names: [Int: String] = [:]
        let list = rows.map { row -> TopProcess in
            let name = self.names[row.pid] ?? ProcessReader.displayName(pid: row.pid, command: row.command)
            names[row.pid] = name
            return TopProcess(pid: row.pid, name: name, usage: row.usage)
        }
        self.names = names
        return list
    }
    
    static func displayName(pid: Int, command: String) -> String {
        var name: String = command
        if let app = NSRunningApplication(processIdentifier: pid_t(pid)), let n = app.localizedName {
            name = n
        }
        if command.contains("com.apple.Virtua") && name.contains("Docker") {
            name = "Docker"
        }
        return name
    }
    
    private static let dynGetResponsiblePidFunc: UnsafeMutableRawPointer? = {
        let result = dlsym(UnsafeMutableRawPointer(bitPattern: -1), "responsibility_get_pid_responsible_for_pid")
        if result == nil {
            error("Error loading responsibility_get_pid_responsible_for_pid")
        }
        return result
    }()
    
    static func getResponsiblePid(_ childPid: Int) -> Int {
        guard ProcessReader.dynGetResponsiblePidFunc != nil else {
            return childPid
        }
        let responsiblePid = unsafeBitCast(ProcessReader.dynGetResponsiblePidFunc, to: dynGetResponsiblePidFuncType.self)(CInt(childPid))
        guard responsiblePid != -1 else {
            return childPid
        }
        return Int(responsiblePid)
    }
}
