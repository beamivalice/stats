//
//  process.swift
//  Kit
//
//  Created by Serhiy Mytrovtsiy on 05/01/2024
//  Using Swift 5.0
//  Running on macOS 14.3
//
//  Copyright © 2024 Serhiy Mytrovtsiy. All rights reserved.
//

import Cocoa

public protocol Process_p {
    var pid: Int { get }
    var name: String { get }
    var icon: NSImage { get }
}

public typealias ProcessHeader = (title: String, color: NSColor?)

public class ProcessesView: NSStackView {
    public var count: Int {
        self.list.count
    }
    
    private let values: [ProcessHeader]
    private let showPID: Bool
    private let showChart: Bool
    private var list: [ProcessView] = []
    private var header: ProcessView? = nil
    private var windowObserver: NSObjectProtocol? = nil
    
    public init(frame: NSRect = .zero, values: [ProcessHeader], n: Int = 0, showPID: Bool = false, showChart: Bool = false) {
        self.values = values
        self.showPID = showPID
        self.showChart = showChart
        
        super.init(frame: frame)
        
        self.orientation = .vertical
        self.distribution = .fill
        self.setHuggingPriority(.required, for: .horizontal)
        self.spacing = 0
        
        let header = self.makeRow(header: true)
        self.addArrangedSubview(header)
        self.header = header
        self.setNumberOfProcesses(n)
    }
    
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
    
    deinit {
        if let observer = self.windowObserver {
            NotificationCenter.default.removeObserver(observer)
        }
    }
    
    public override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        
        if let observer = self.windowObserver {
            NotificationCenter.default.removeObserver(observer)
            self.windowObserver = nil
        }
        self.setLock(false)
        if let window = self.window {
            self.windowObserver = NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: window, queue: .main) { [weak self] _ in
                self?.setLock(false)
            }
        }
    }
    
    public override func viewDidHide() {
        super.viewDidHide()
        self.setLock(false)
    }
    
    private func makeRow(header: Bool = false, alternate: Bool = false) -> ProcessView {
        let detailed = self.showPID || self.showChart
        let size = CGSize(width: self.frame.width > 0 ? self.frame.width : 264, height: detailed ? (header ? 24 : 28) : ProcessView.height)
        return ProcessView(size: size, values: self.values, showPID: self.showPID, showChart: self.showChart, header: header, alternate: detailed && alternate)
    }
    
    public func setNumberOfProcesses(_ n: Int) {
        let count = max(n, 0)
        while self.list.count > count {
            self.list.removeLast().removeFromSuperview()
        }
        for i in self.list.count..<count {
            let view = self.makeRow(alternate: i % 2 == 0)
            self.addArrangedSubview(view)
            self.list.append(view)
        }
    }
    
    public func setLock(_ newValue: Bool) {
        self.list.forEach{ $0.setLock(newValue) }
    }
    
    public func clear(_ symbol: String = "") {
        self.list.forEach{ $0.clear(symbol) }
    }
    
    public func set(_ idx: Int, _ process: Process_p?, _ values: [String], usage: ColorValue? = nil) {
        if self.list.indices.contains(idx) {
            self.list[idx].set(process, values, usage: usage)
        }
    }
    
    public func setColor(_ idx: Int, _ newColor: NSColor) {
        self.header?.setColor(idx, newColor)
    }
}

public class ProcessView: NSStackView {
    static let height: CGFloat = 22
    
    private let header: Bool
    private let alternate: Bool
    private let detailed: Bool
    private var pid: Int? = nil
    private var lock: Bool = false
    private var hovered: Bool = false
    
    private var imageView: NSImageView = NSImageView()
    private var killView: NSButton = NSButton()
    private var labelView: LabelField = {
        let view = LabelField()
        view.cell?.truncatesLastVisibleLine = true
        view.lineBreakMode = .byTruncatingTail
        view.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return view
    }()
    private var pidView: LabelField? = nil
    private var bar: BarChartView? = nil
    private var valueViews: [ValueField] = []
    private var colorViews: [Int: ColorView] = [:]
    
    public convenience init(size: CGSize = CGSize(width: 264, height: 22), n: Int = 1, showPID: Bool = false, showChart: Bool = false) {
        self.init(size: size, values: Array(repeating: ("", nil), count: n), showPID: showPID, showChart: showChart, header: false, alternate: false)
    }
    
    fileprivate init(size: CGSize, values: [ProcessHeader], showPID: Bool, showChart: Bool, header: Bool, alternate: Bool) {
        self.header = header
        self.alternate = alternate
        self.detailed = showPID || showChart
        
        super.init(frame: NSRect(origin: .zero, size: size))
        
        self.wantsLayer = true
        self.orientation = .horizontal
        self.alignment = .centerY
        self.distribution = self.detailed ? .fill : .fillProportionally
        self.spacing = self.detailed ? Constants.Settings.margin : 0
        self.layer?.cornerRadius = 3
        if self.detailed {
            self.edgeInsets = NSEdgeInsets(top: 0, left: 6, bottom: 0, right: 6)
            self.labelView.textColor = .labelColor
        } else {
            self.widthAnchor.constraint(equalToConstant: size.width).isActive = true
        }
        self.heightAnchor.constraint(equalToConstant: size.height).isActive = true
        
        let imageBox = NSView()
        let iconSize: CGFloat = self.detailed ? 18 : 12
        self.imageView.translatesAutoresizingMaskIntoConstraints = false
        self.imageView.imageScaling = .scaleProportionallyDown
        self.killView.bezelStyle = .regularSquare
        self.killView.translatesAutoresizingMaskIntoConstraints = false
        self.killView.imageScaling = .scaleNone
        self.killView.image = iconFromSymbol(name: "xmark", scale: .small)
        self.killView.contentTintColor = .secondaryLabelColor
        self.killView.isBordered = false
        self.killView.action = #selector(self.kill)
        self.killView.target = self
        self.killView.toolTip = localizedString("Kill process")
        self.killView.focusRingType = .none
        self.killView.isHidden = true
        self.killView.isEnabled = false
        imageBox.addSubview(self.imageView)
        imageBox.addSubview(self.killView)
        
        if self.detailed {
            let process = NSStackView()
            process.orientation = .horizontal
            process.alignment = .centerY
            process.distribution = .fill
            process.spacing = 6
            process.addArrangedSubview(imageBox)
            process.addArrangedSubview(self.labelView)
            self.addArrangedSubview(process)
            if showChart {
                process.widthAnchor.constraint(equalTo: self.widthAnchor, multiplier: 0.35).isActive = true
            }
        } else {
            self.addArrangedSubview(imageBox)
            self.addArrangedSubview(self.labelView)
        }
        
        if showPID {
            let field = LabelField(header ? "PID" : "")
            field.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
            field.widthAnchor.constraint(equalToConstant: 54).isActive = true
            self.addArrangedSubview(field)
            self.pidView = field
        }
        if showChart {
            let bar = BarChartView(size: 8, horizontal: true, animation: false)
            bar.heightAnchor.constraint(equalToConstant: 8).isActive = true
            bar.setAccessibilityElement(false)
            bar.alphaValue = header ? 0 : 1
            self.addArrangedSubview(bar)
            self.bar = bar
        }
        self.valuesViews(values).forEach{ self.addArrangedSubview($0) }
        
        NSLayoutConstraint.activate([
            imageBox.widthAnchor.constraint(equalToConstant: self.detailed ? iconSize : size.height),
            imageBox.heightAnchor.constraint(equalToConstant: size.height),
            self.imageView.leadingAnchor.constraint(equalTo: imageBox.leadingAnchor, constant: self.detailed ? 0 : 2),
            self.imageView.centerYAnchor.constraint(equalTo: imageBox.centerYAnchor),
            self.imageView.widthAnchor.constraint(equalToConstant: iconSize),
            self.imageView.heightAnchor.constraint(equalToConstant: iconSize),
            self.killView.centerXAnchor.constraint(equalTo: self.imageView.centerXAnchor),
            self.killView.centerYAnchor.constraint(equalTo: self.imageView.centerYAnchor),
            self.killView.widthAnchor.constraint(equalToConstant: iconSize),
            self.killView.heightAnchor.constraint(equalToConstant: iconSize),
            self.labelView.heightAnchor.constraint(equalToConstant: 16)
        ])
        
        if header {
            self.labelView.stringValue = localizedString("Process")
            let fields: [NSTextField] = [self.labelView] + self.valueViews + [self.pidView].compactMap{ $0 }
            fields.forEach {
                $0.font = .systemFont(ofSize: 11, weight: .medium)
                $0.textColor = .tertiaryLabelColor
                $0.toolTip = $0.stringValue
            }
        } else {
            self.addTrackingArea(NSTrackingArea(
                rect: .zero,
                options: [.activeAlways, .mouseEnteredAndExited, .inVisibleRect],
                owner: self,
                userInfo: nil
            ))
        }
    }
    
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
    
    private func valuesViews(_ values: [ProcessHeader]) -> [NSView] {
        var list: [NSView] = []
        let width: CGFloat = self.detailed ? 64 : 68
        
        for (i, value) in values.enumerated() {
            if self.header && values.count > 1, let color = value.color {
                let container = NSView()
                let block = ColorView(color: color, state: true, radius: 4)
                block.translatesAutoresizingMaskIntoConstraints = false
                block.toolTip = value.title
                container.addSubview(block)
                NSLayoutConstraint.activate([
                    block.trailingAnchor.constraint(equalTo: container.trailingAnchor),
                    block.centerYAnchor.constraint(equalTo: container.centerYAnchor),
                    block.widthAnchor.constraint(equalToConstant: 12),
                    block.heightAnchor.constraint(equalToConstant: 12),
                    container.widthAnchor.constraint(equalToConstant: width),
                    container.heightAnchor.constraint(equalToConstant: ProcessView.height)
                ])
                self.colorViews[i] = block
                list.append(container)
            } else {
                let field = ValueField(self.header ? value.title : "")
                if self.detailed {
                    field.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
                } else if values.count != 1 {
                    field.font = .systemFont(ofSize: 10, weight: .regular)
                }
                if self.header {
                    field.widthAnchor.constraint(greaterThanOrEqualToConstant: width).isActive = true
                    field.setContentCompressionResistancePriority(.required, for: .horizontal)
                } else {
                    field.widthAnchor.constraint(equalToConstant: width).isActive = true
                }
                self.valueViews.append(field)
                list.append(field)
            }
        }
        
        return list
    }
    
    public override var wantsUpdateLayer: Bool { true }
    
    public override func updateLayer() {
        if self.lock {
            self.layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(0.1).cgColor
        } else if self.hovered {
            self.layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(0.05).cgColor
        } else {
            self.layer?.backgroundColor = self.alternate ? NSColor.alternatingContentBackgroundColors[1].cgColor : NSColor.clear.cgColor
        }
    }
    
    public override func mouseEntered(with: NSEvent) {
        guard !self.header else { return }
        self.hovered = true
        if self.lock {
            self.imageView.isHidden = true
            self.killView.isHidden = false
        }
        self.needsDisplay = true
    }
    
    public override func mouseExited(with: NSEvent) {
        self.hovered = false
        self.imageView.isHidden = false
        self.killView.isHidden = true
        self.needsDisplay = true
    }
    
    public override func mouseDown(with: NSEvent) {
        guard !self.header, self.pid != nil else { return }
        self.setLock(!self.lock)
    }
    
    fileprivate func set(_ process: Process_p?, _ values: [String], usage: ColorValue?) {
        if self.lock && process?.pid != self.pid { return }
        guard let process else {
            self.clear()
            return
        }
        
        // rows refresh every second; unchanged text and tooltips are not reassigned because each assignment
        // invalidates layout (and a tooltip rebuilds its tracking area)
        ProcessView.assign(self.labelView, process.name)
        for (i, field) in self.valueViews.enumerated() {
            ProcessView.assign(field, values.indices.contains(i) ? values[i] : "")
        }
        if self.pid != process.pid || self.imageView.image == nil {
            self.imageView.image = process.icon
        }
        self.pid = process.pid
        if let pidView = self.pidView {
            ProcessView.assign(pidView, "\(process.pid)")
        }
        if self.killView.isEnabled != (process.pid > 0) {
            self.killView.isEnabled = process.pid > 0
        }
        if let usage {
            let value = usage.value.isFinite ? min(max(usage.value, 0), 1) : 0
            self.bar?.setValue(ColorValue(value, color: usage.color))
        } else {
            self.bar?.setValue(ColorValue(0))
        }
        if let bar = self.bar, bar.toolTip != values.first {
            bar.toolTip = values.first
        }
        let toolTip = self.detailed ? "\(process.name) (PID: \(process.pid)) • \(values.joined(separator: ", "))" : "pid: \(process.pid)"
        if self.toolTip != toolTip {
            self.toolTip = toolTip
        }
    }
    
    private static func assign(_ field: NSTextField, _ value: String) {
        if field.stringValue != value {
            field.stringValue = value
        }
    }
    
    fileprivate func clear(_ symbol: String = "") {
        self.labelView.stringValue = symbol
        self.pidView?.stringValue = symbol
        self.valueViews.forEach({ $0.stringValue = symbol })
        self.bar?.setValue(ColorValue(0))
        self.bar?.toolTip = nil
        self.imageView.image = nil
        self.killView.isEnabled = false
        self.pid = nil
        self.setLock(false)
        self.toolTip = symbol
    }
    
    fileprivate func setLock(_ state: Bool) {
        self.lock = state && self.pid != nil
        self.imageView.isHidden = self.lock
        self.killView.isHidden = !self.lock
        self.needsDisplay = true
    }
    
    fileprivate func setColor(_ idx: Int, _ color: NSColor) {
        self.colorViews[idx]?.setColor(color)
    }
    
    @objc private func kill() {
        if let pid = self.pid, pid > 0 {
            _ = syncShell("kill -9 \(pid)")
            self.clear()
        }
    }
}

// MARK: - Process sampling

// Per-process CPU and memory for the CPU and RAM popups without spawning `ps`/`top` every tick.
//
// Processes this app may inspect (the user's own) are read with libproc on every call: CPU from the change in
// user+system time since the previous sweep, memory as the physical footprint (what Activity Monitor shows).
// Root and other users' processes can only be read by setuid tools, so while a popup is open one long-running
// `top -l 0 -s 5` fills them in (one ~30-100 ms sample every 5 s instead of a `ps` (~25 ms) or `top -l 1` (~150 ms) every second).
public final class ProcessSampler {
    public static let shared = ProcessSampler()
    
    public struct Sample {
        public let pid: Int
        public let command: String
        public let cpu: Double // percent of one core
        public let memory: Int64 // physical footprint in bytes
    }
    
    private static let topInterval = 5
    
    private let lock = NSLock()
    private var consumers: Set<String> = []
    private var stream: TopStream?
    private var others: [Int: Sample] = [:]
    private var previous: [Int32: UInt64] = [:]
    private var previousAt: UInt64 = 0
    private var last: (at: UInt64, list: [Sample])?
    private var commands: [Int32: String] = [:]
    private var pidBuffer: [pid_t] = []
    private var deniedPids: Set<pid_t> = []
    private let timebase: mach_timebase_info_data_t = {
        var info = mach_timebase_info_data_t()
        mach_timebase_info(&info)
        return info
    }()
    
    // A consumer (a visible popup) keeps the `top` stream for other users' processes running.
    public func acquire(_ consumer: String) {
        self.lock.lock()
        defer { self.lock.unlock() }
        self.consumers.insert(consumer)
        guard self.stream == nil else { return }
        let stream = TopStream()
        stream.ensure(arguments: ["-l", "0", "-s", "\(Self.topInterval)", "-F", "-R", "-stats", "pid,cpu,mem,command"]) { [weak self] rows in
            self?.receive(rows)
        }
        self.stream = stream
    }
    
    public func release(_ consumer: String) {
        self.lock.lock()
        defer { self.lock.unlock() }
        self.consumers.remove(consumer)
        guard self.consumers.isEmpty else { return }
        self.stream?.stop()
        self.stream = nil
        self.others = [:]
        self.previous = [:]
        self.last = nil
        self.commands = [:]
        self.pidBuffer = []
        self.deniedPids = []
    }
    
    // All processes: the user's own measured now, the rest from the latest `top` sample (if a consumer is active).
    public func sample() -> [Sample] {
        self.lock.lock()
        defer { self.lock.unlock() }
        let now = mach_absolute_time()
        if let last = self.last, self.nanoseconds(now - last.at) < 500_000_000 {
            return last.list
        }
        
        // without a recent baseline every CPU value would be zero, so take a short one first
        if self.previous.isEmpty || self.nanoseconds(now - self.previousAt) > 5_000_000_000 {
            _ = self.sweep()
            self.lock.unlock()
            usleep(200_000)
            self.lock.lock()
        }
        
        var list = self.sweep()
        if !self.others.isEmpty {
            list.reserveCapacity(list.count + self.others.count)
            for (pid, sample) in self.others {
                if let pid32 = Int32(exactly: pid), self.previous[pid32] != nil { continue }
                list.append(sample)
            }
        }
        self.last = (mach_absolute_time(), list)
        return list
    }
    
    private func sweep() -> [Sample] {
        if self.pidBuffer.isEmpty {
            self.pidBuffer = [pid_t](repeating: 0, count: 8192)
        }
        let count = Int(proc_listallpids(&self.pidBuffer, Int32(MemoryLayout<pid_t>.size * self.pidBuffer.count)))
        guard count > 0 else { return [] }
        
        let n = min(count, self.pidBuffer.count)
        let now = mach_absolute_time()
        let elapsed = self.previousAt == 0 ? 0 : self.nanoseconds(now - self.previousAt)
        let skipDenied = !self.others.isEmpty
        var current: [Int32: UInt64] = Dictionary(minimumCapacity: self.previous.count)
        var commands: [Int32: String] = Dictionary(minimumCapacity: self.commands.count)
        var nextDenied: Set<pid_t> = Set(minimumCapacity: self.deniedPids.count)
        var list: [Sample] = []
        list.reserveCapacity(max(self.previous.count, 64))
        
        for i in 0..<n {
            let pid = self.pidBuffer[i]
            guard pid > 0 else { continue }
            if skipDenied && self.deniedPids.contains(pid) {
                nextDenied.insert(pid)
                continue
            }
            var usage = rusage_info_v4()
            let result = withUnsafeMutablePointer(to: &usage) {
                $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
                    proc_pid_rusage(pid, RUSAGE_INFO_V4, $0)
                }
            }
            guard result == 0 else {
                if errno == EPERM {
                    nextDenied.insert(pid)
                }
                continue
            }
            
            let time = usage.ri_user_time + usage.ri_system_time
            current[pid] = time
            var cpu: Double = 0
            if elapsed > 0, let before = self.previous[pid], time >= before {
                cpu = Double(self.nanoseconds(time - before)) / Double(elapsed) * 100
            } else if usage.ri_proc_start_abstime > 0, now > usage.ri_proc_start_abstime,
                      self.nanoseconds(now - usage.ri_proc_start_abstime) >= 500_000_000 {
                // first sighting (e.g. short-lived build jobs): average since the process started, roughly what ps
                // reports; processes younger than half a second get a real delta on the next sweep instead
                cpu = Double(self.nanoseconds(time)) / Double(self.nanoseconds(now - usage.ri_proc_start_abstime)) * 100
            }
            cpu = (cpu * 10).rounded() / 10
            
            let command = self.commands[pid] ?? Self.command(pid)
            commands[pid] = command
            list.append(Sample(pid: Int(pid), command: command, cpu: cpu, memory: Int64(clamping: usage.ri_phys_footprint)))
        }
        
        self.deniedPids = nextDenied
        self.previous = current
        self.previousAt = now
        self.commands = commands
        return list
    }
    
    private func receive(_ rows: [Substring]) {
        var others: [Int: Sample] = [:]
        for row in rows {
            guard let sample = Self.parseTopRow(row) else { continue }
            others[sample.pid] = sample
        }
        self.lock.lock()
        if self.stream != nil {
            self.others = others
        }
        self.lock.unlock()
    }
    
    private func nanoseconds(_ ticks: UInt64) -> UInt64 {
        ticks / UInt64(self.timebase.denom) * UInt64(self.timebase.numer)
    }
    
    private static func command(_ pid: pid_t) -> String {
        var buffer = [CChar](repeating: 0, count: Int(MAXCOMLEN) * 2 + 1)
        guard proc_name(pid, &buffer, UInt32(buffer.count)) > 0 else { return "\(pid)" }
        return String(cString: buffer)
    }
    
    // "PID %CPU MEM COMMAND" row of `top -stats pid,cpu,mem,command`, e.g. "174  12.3  1442M+ WindowServer"
    public static func parseTopRow(_ row: Substring) -> Sample? {
        let tokens = row.split(separator: " ", maxSplits: 3, omittingEmptySubsequences: true)
        guard tokens.count == 4 else { return nil }
        var pidToken = tokens[0]
        if pidToken.hasSuffix("*") {
            pidToken = pidToken.dropLast()
        }
        guard let pid = Int(pidToken), let cpu = Double(tokens[1]), let memory = Self.bytes(tokens[2]) else { return nil }
        return Sample(pid: pid, command: String(tokens[3]).trimmingCharacters(in: .whitespaces), cpu: cpu, memory: memory)
    }
    
    // top memory values: "611M", "1442M+", "1608K", "11G-", "512B"
    public static func bytes(_ token: Substring) -> Int64? {
        var value = token
        while let last = value.last, last == "+" || last == "-" {
            value = value.dropLast()
        }
        guard let unit = value.last else { return nil }
        let multiplier: Double?
        switch unit {
        case "B": multiplier = 1
        case "K": multiplier = 1024
        case "M": multiplier = 1024 * 1024
        case "G": multiplier = 1024 * 1024 * 1024
        case "T": multiplier = 1024 * 1024 * 1024 * 1024
        default: multiplier = nil
        }
        if let multiplier, let number = Double(value.dropLast()) {
            return Int64(number * multiplier)
        }
        return Int64(value)
    }
}

// A long-running `top -l 0` whose samples are handed over as they arrive. top flushes each sample in one write,
// so a sample is complete once output pauses briefly (or the next sample's header starts).
internal final class TopStream {
    private let queue = DispatchQueue(label: "eu.exelban.Stats.TopStream")
    private var task: Process?
    private var arguments: [String] = []
    private var buffer = Data()
    private var rows: [Substring] = []
    private var inRows = false
    private var generation: UInt = 0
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
        if let task = self.task, task.isRunning {
            task.terminate()
        }
    }
    
    private func startLocked(_ arguments: [String]) {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/bin/top")
        task.arguments = arguments
        let output = Pipe()
        task.standardOutput = output
        task.standardError = FileHandle.nullDevice
        task.standardInput = FileHandle.nullDevice
        
        self.arguments = arguments
        self.buffer.removeAll(keepingCapacity: true)
        self.rows = []
        self.inRows = false
        
        output.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            if data.isEmpty {
                handle.readabilityHandler = nil
                return
            }
            self?.queue.async { [weak self] in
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
        self.generation &+= 1
    }
    
    private func consume(_ data: Data) {
        self.buffer.append(data)
        var offset = self.buffer.startIndex
        let end = self.buffer.endIndex
        while offset < end, let newline = self.buffer[offset..<end].firstIndex(of: 0x0A) {
            let lineData = self.buffer[offset..<newline]
            offset = self.buffer.index(after: newline)
            let line = Substring(String(decoding: lineData, as: UTF8.self))
            let trimmed = line.drop(while: { $0 == " " })
            
            if trimmed.hasPrefix("PID") {
                self.inRows = true
                self.rows.removeAll(keepingCapacity: true)
                continue
            }
            guard self.inRows else { continue }
            if trimmed.isEmpty || trimmed.hasPrefix("Processes:") {
                self.flush()
                continue
            }
            self.rows.append(line)
        }
        if offset > self.buffer.startIndex {
            if offset == end {
                self.buffer.removeAll(keepingCapacity: true)
            } else {
                self.buffer.removeSubrange(self.buffer.startIndex..<offset)
            }
        }
        
        // the sample ends when top stops writing; flush once no more data arrives for 50 ms
        guard self.inRows else { return }
        self.generation &+= 1
        let generation = self.generation
        self.queue.asyncAfter(deadline: .now() + .milliseconds(50)) { [weak self] in
            guard let self, self.generation == generation else { return }
            self.flush()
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
