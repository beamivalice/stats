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
    
    // While the popup is open, one long-running `top` streams a sample every interval instead of a new `top -l 1`
    // being spawned each tick: a spawn costs ~150 ms of CPU (setuid top scans every process from scratch), a streamed
    // sample ~30 ms. `top` is kept (rather than libproc) because only it can read root and other users' processes.
    private let stream = TopStream()
    private var names: [Int: String] = [:]
    private let namesLock = NSLock()
    
    public override func read() {
        if self.numberOfProcesses == 0 {
            self.stream.stop()
            return
        }
        
        if self.active && !self.isLocked {
            let arguments = self.topArguments(samples: 0)
            self.stream.ensure(arguments: arguments) { [weak self] lines in
                guard let self, self.active, !self.isLocked else { return }
                self.deliver(lines)
            }
            return
        }
        
        // one-off read (popup content prepared before it is opened): a single sample
        self.stream.stop()
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/bin/top")
        task.arguments = self.topArguments(samples: 1)
        
        let outputPipe = Pipe()
        let errorPipe = Pipe()
        
        defer {
            outputPipe.fileHandleForReading.closeFile()
            errorPipe.fileHandleForReading.closeFile()
        }
        
        task.standardOutput = outputPipe
        task.standardError = errorPipe
        
        do {
            try task.run()
        } catch let err {
            error("top(): \(err.localizedDescription)", log: self.log)
            return
        }
        
        let outputData = outputPipe.fileHandleForReading.readDataToEndOfFile()
        _ = errorPipe.fileHandleForReading.readDataToEndOfFile()
        let output = String(decoding: outputData, as: UTF8.self)
        guard !output.isEmpty else { return }
        
        var lines: [Substring] = []
        var header = false
        for line in output.split(separator: "\n", omittingEmptySubsequences: true) {
            if !header {
                header = line.hasPrefix("PID")
                continue
            }
            lines.append(line)
        }
        self.deliver(lines)
    }
    
    public override func pause() {
        super.pause()
        self.stream.stop()
    }
    
    public override func stop() {
        super.stop()
        self.stream.stop()
    }
    
    private func topArguments(samples: Int) -> [String] {
        let interval = max(1, Int((self.interval ?? Double(self.defaultInterval)).rounded()))
        var arguments = ["-l", "\(samples)", "-s", "\(interval)", "-F", "-R", "-o", "mem"]
        if !self.combinedProcesses {
            arguments += ["-n", "\(self.numberOfProcesses)"]
        }
        return arguments + ["-stats", "pid,command,mem"]
    }
    
    private func deliver(_ lines: [Substring]) {
        self.namesLock.lock()
        var names: [Int: String] = [:]
        var processes: [TopProcess] = []
        for line in lines {
            guard let parsed = ProcessReader.parseLine(line) else { continue }
            let name = self.names[parsed.pid] ?? ProcessReader.displayName(pid: parsed.pid, command: parsed.command)
            names[parsed.pid] = name
            processes.append(TopProcess(pid: parsed.pid, name: name, usage: parsed.usage))
        }
        self.names = names
        self.namesLock.unlock()
        
        if !self.combinedProcesses {
            self.callback(processes)
            return
        }
        
        var processGroups: [Int: [TopProcess]] = [:]
        for process in processes {
            processGroups[ProcessReader.getResponsiblePid(process.pid), default: []].append(process)
        }
        
        var result: [TopProcess] = []
        for (responsiblePid, processes) in processGroups {
            let totalUsage = processes.reduce(0) { $0 + $1.usage }
            let name: String
            if let app = NSRunningApplication(processIdentifier: pid_t(responsiblePid)), let appName = app.localizedName {
                name = appName
            } else {
                name = processes[0].name
            }
            result.append(TopProcess(pid: responsiblePid, name: name, usage: totalUsage))
        }
        
        result.sort { $0.usage > $1.usage }
        self.callback(Array(result.prefix(self.numberOfProcesses)))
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
    
    static public func parseProcess(_ raw: String) -> TopProcess {
        guard let parsed = ProcessReader.parseLine(Substring(raw)) else {
            return TopProcess(pid: 0, name: raw.trimmingCharacters(in: .whitespaces), usage: 0)
        }
        return TopProcess(pid: parsed.pid, name: ProcessReader.displayName(pid: parsed.pid, command: parsed.command), usage: parsed.usage)
    }
    
    // Parses one `top -stats pid,command,mem` row ("7163* AutoCAD LT 2023  11G  ", "174 WindowServer 1442M+")
    // without regular expressions; usage keeps the historical units (MB * 1e6, with the same suffix rules).
    static func parseLine(_ raw: Substring) -> (pid: Int, command: String, usage: Double)? {
        var tokens = raw.split(separator: " ", omittingEmptySubsequences: true)
        guard tokens.count >= 2, var pidToken = tokens.first else { return nil }
        if pidToken.hasSuffix("*") {
            pidToken = pidToken.dropLast()
        }
        guard !pidToken.isEmpty, pidToken.allSatisfy({ $0.isASCII && $0.isNumber }), let pid = Int(pidToken) else { return nil }
        tokens.removeFirst()
        if tokens.first == "*" {
            tokens.removeFirst()
        }
        guard let usageString = tokens.popLast() else { return nil }
        while let last = tokens.last, last.allSatisfy({ $0 == "+" || $0 == "-" }) {
            tokens.removeLast()
        }
        let command = tokens.joined(separator: " ")
        
        var usage = Double(usageString.filter("01234567890.".contains)) ?? 0
        if usageString.last == "G" {
            usage *= 1024 // apply gigabyte multiplier
        } else if usageString.last == "K" {
            usage /= 1024 // apply kilobyte divider
        } else if usageString.last == "M" && usageString.count == 5 {
            usage /= 1024
            usage *= 1000
        }
        return (pid, command, usage * Double(1000 * 1000))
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
}

// A long-running `top -l 0` whose samples are parsed as they arrive. Each sample's process rows follow a
// "PID ..." header; a sample is complete when the next sample's header block starts or, with `-n N`, after N rows.
internal final class TopStream {
    private let queue = DispatchQueue(label: "eu.exelban.Stats.RAM.TopStream")
    private var task: Process?
    private var arguments: [String] = []
    private var buffer = Data()
    private var rows: [Substring] = []
    private var inRows = false
    private var expectedRows: Int?
    private var handler: (([Substring]) -> Void)?
    
    func ensure(arguments: [String], handler: @escaping ([Substring]) -> Void) {
        self.queue.sync {
            self.handler = handler
            if let task = self.task, task.isRunning, self.arguments == arguments { return }
            self.stopLocked()
            self.startLocked(arguments)
        }
    }
    
    func stop() {
        self.queue.sync { self.stopLocked() }
    }
    
    deinit {
        self.task?.terminate()
    }
    
    private func startLocked(_ arguments: [String]) {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/bin/top")
        task.arguments = arguments
        let output = Pipe()
        task.standardOutput = output
        task.standardError = FileHandle.nullDevice
        task.standardInput = FileHandle.nullDevice
        
        if let index = arguments.firstIndex(of: "-n"), arguments.indices.contains(index + 1) {
            self.expectedRows = Int(arguments[index + 1])
        } else {
            self.expectedRows = nil
        }
        self.arguments = arguments
        self.buffer.removeAll(keepingCapacity: true)
        self.rows = []
        self.inRows = false
        
        output.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            guard let self else { return }
            if data.isEmpty {
                handle.readabilityHandler = nil
                return
            }
            self.queue.async { [weak self] in
                guard let self, self.task === task else { return }
                self.consume(data)
            }
        }
        
        do {
            try task.run()
            self.task = task
        } catch {
            output.fileHandleForReading.readabilityHandler = nil
            self.task = nil
        }
    }
    
    private func stopLocked() {
        guard let task = self.task else { return }
        (task.standardOutput as? Pipe)?.fileHandleForReading.readabilityHandler = nil
        if task.isRunning {
            task.terminate()
        }
        self.task = nil
        self.buffer.removeAll()
        self.rows = []
        self.inRows = false
    }
    
    private func consume(_ data: Data) {
        self.buffer.append(data)
        while let newline = self.buffer.firstIndex(of: 0x0A) {
            let lineData = self.buffer[self.buffer.startIndex..<newline]
            self.buffer.removeSubrange(self.buffer.startIndex...newline)
            let line = Substring(String(decoding: lineData, as: UTF8.self))
            let trimmed = line.drop(while: { $0 == " " })
            
            if trimmed.hasPrefix("PID") {
                self.inRows = true
                self.rows = []
                continue
            }
            guard self.inRows else { continue }
            if trimmed.isEmpty || trimmed.hasPrefix("Processes:") {
                self.flush()
                continue
            }
            self.rows.append(line)
            if let expected = self.expectedRows, self.rows.count >= expected {
                self.flush()
            }
        }
    }
    
    private func flush() {
        guard self.inRows else { return }
        self.inRows = false
        let rows = self.rows
        self.rows = []
        guard !rows.isEmpty, let handler = self.handler else { return }
        DispatchQueue.global(qos: .utility).async {
            handler(rows)
        }
    }
}
