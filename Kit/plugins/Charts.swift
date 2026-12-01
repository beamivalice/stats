//
//  Chart.swift
//  Kit
//
//  Created by Serhiy Mytrovtsiy on 17/04/2020.
//  Using Swift 5.0.
//  Running on macOS 10.15.
//
//  Copyright © 2020 Serhiy Mytrovtsiy. All rights reserved.
//
// swiftlint:disable file_length

import Cocoa
import QuartzCore

private func sanitized(_ values: [ColorValue]) -> [ColorValue] {
    values.map { v in
        guard !v.value.isFinite else { return v }
        var clean = ColorValue(0, color: v.color)
        clean.ts = v.ts
        return clean
    }
}

internal func scaleValue(scale: Scale = .linear, value: Double, maxValue: Double, zeroValue: Double, maxHeight: CGFloat, limit: Double) -> CGFloat {
    var value = value
    if scale == .none && value > 1 && maxValue != 0 {
        value /= maxValue
    }
    var localMaxValue = maxValue
    var y = value * maxHeight
    
    switch scale {
    case .square:
        if value > 0 {
            value = sqrt(value)
        }
        if localMaxValue > 0 {
            localMaxValue = sqrt(maxValue)
        }
    case .cube:
        if value > 0 {
            value = cbrt(value)
        }
        if localMaxValue > 0 {
            localMaxValue = cbrt(maxValue)
        }
    case .logarithmic:
        if value > 0 {
            value = log(value/zeroValue)
        }
        if localMaxValue > 0 {
            localMaxValue = log(maxValue/zeroValue)
        }
    case .fixed:
        if value > limit {
            value = limit
        }
        localMaxValue = limit
    default: break
    }
    
    if value < 0 {
        value = 0
    }
    if localMaxValue <= 0 {
        localMaxValue = 1
    }
    
    if scale != .none {
        y = (maxHeight * value)/localMaxValue
    }
    
    return y
}

private func drawToolTip(_ frame: NSRect, _ point: CGPoint, value: String, subtitle: String? = nil) {
    guard !value.isEmpty else { return }
    
    let compact = frame.height < 100 || frame.width < 220
    let margin: CGFloat = compact ? 3 : 6
    let available = frame.insetBy(dx: margin, dy: margin)
    let paddingX: CGFloat = compact ? 6 : 10
    let paddingY: CGFloat = compact ? 3 : 7
    let spacing: CGFloat = compact ? 1 : 3
    let gap: CGFloat = compact ? 8 : 12
    
    let paragraph = NSMutableParagraphStyle()
    paragraph.lineBreakMode = .byTruncatingTail
    
    let valueString = NSAttributedString(string: value, attributes: [
        .font: NSFont.monospacedDigitSystemFont(ofSize: compact ? 11 : 12, weight: .semibold),
        .foregroundColor: NSColor.labelColor,
        .paragraphStyle: paragraph
    ])
    
    let subtitleString = NSAttributedString(string: subtitle ?? "", attributes: [
        .font: NSFont.monospacedDigitSystemFont(ofSize: compact ? 9 : 10, weight: .regular),
        .foregroundColor: NSColor.secondaryLabelColor,
        .paragraphStyle: paragraph
    ])
    
    let valueHeight = ceil(valueString.size().height)
    let subtitleHeight = ceil(subtitleString.size().height)
    let showSubtitle = subtitle != nil && valueHeight + subtitleHeight + spacing + paddingY*2 <= available.height
    
    let width = min(
        ceil(max(valueString.size().width, showSubtitle ? subtitleString.size().width : 0)) + paddingX*2,
        available.width
    )
    let height = valueHeight + (showSubtitle ? subtitleHeight + spacing : 0) + paddingY*2
    guard width > paddingX*2, height <= available.height else { return }
    
    let x = point.x + width + gap > available.maxX ? point.x - width - gap : point.x + gap
    let y = point.y + height + gap > available.maxY ? point.y - height - gap : point.y + gap
    let rect = CGRect(
        x: max(available.minX, min(x, available.maxX - width)),
        y: max(available.minY, min(y, available.maxY - height)),
        width: width,
        height: height
    )
    
    let radius: CGFloat = compact ? 6 : 8
    let box = NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius)
    
    NSGraphicsContext.saveGraphicsState()
    let shadow = NSShadow()
    shadow.shadowColor = NSColor.black.withAlphaComponent(0.12)
    shadow.shadowBlurRadius = compact ? 4 : 8
    shadow.shadowOffset = NSSize(width: 0, height: compact ? -1 : -2)
    shadow.set()
    
    NSColor.windowBackgroundColor.setFill()
    box.fill()
    NSGraphicsContext.restoreGraphicsState()
    
    NSColor.separatorColor.setStroke()
    box.lineWidth = 0.5
    box.stroke()
    
    valueString.draw(in: CGRect(
        x: rect.minX+paddingX,
        y: rect.maxY-paddingY-valueHeight,
        width: width-paddingX*2,
        height: valueHeight
    ))
    if showSubtitle {
        subtitleString.draw(in: CGRect(
            x: rect.minX+paddingX,
            y: rect.minY+paddingY,
            width: width-paddingX*2,
            height: subtitleHeight
        ))
    }
}

public class ChartView: NSView {
    public var id: String = UUID().uuidString
    fileprivate let stateQueue: DispatchQueue
    
    fileprivate var animationEnabled: Bool = false
    fileprivate let animationDuration: CFTimeInterval = 0.25
    
    fileprivate init(frame: NSRect, queueLabel: String) {
        self.stateQueue = DispatchQueue(label: queueLabel, attributes: .concurrent)
        super.init(frame: frame)
        self.wantsLayer = true
        self.layerContentsRedrawPolicy = .onSetNeedsDisplay
    }
    
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
    
    fileprivate func read<T>(_ block: () -> T) -> T {
        self.stateQueue.sync(execute: block)
    }
    
    fileprivate func write(_ block: @escaping () -> Void) {
        self.stateQueue.async(flags: .barrier, execute: block)
    }
    
    fileprivate func displayIfVisible() {
        self.onMain { [weak self] in
            guard let self, self.window?.isVisible ?? false else { return }
            self.needsDisplay = true
        }
    }
    
    public func setAnimation(_ enabled: Bool) {
        self.write { self.animationEnabled = enabled }
    }
    
    fileprivate var animationsAllowed: Bool {
        self.read { self.animationEnabled } && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    }
    
    fileprivate func onMain(_ block: @escaping () -> Void) {
        if Thread.isMainThread {
            block()
        } else {
            DispatchQueue.main.async(execute: block)
        }
    }
    
    fileprivate func fadeTransition() {
        let transition = CATransition()
        transition.type = .fade
        transition.duration = self.animationDuration
        transition.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        self.layer?.add(transition, forKey: kCATransition)
    }
    
    fileprivate func fadeOrDisplay() {
        self.onMain { [weak self] in
            guard let self, self.window?.isVisible ?? false else { return }
            if self.animationsAllowed {
                self.fadeTransition()
            }
            self.needsDisplay = true
        }
    }
}

private enum ChartDateFormatters {
    private static let lock = NSLock()
    private static let full: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "dd/MM HH:mm:ss"
        return f
    }()
    private static let time: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss"
        return f
    }()
    
    static func fullString(from date: Date) -> String {
        self.lock.lock()
        defer { self.lock.unlock() }
        return self.full.string(from: date)
    }
    
    static func timeString(from date: Date) -> String {
        self.lock.lock()
        defer { self.lock.unlock() }
        return self.time.string(from: date)
    }
}

public final class LineChartData {
    // Fixed-size inline ring of recent positive intervals (zero heap allocation).
    private struct DeltaRing {
        static let maxSlots = 9
        private var d0: TimeInterval = 0
        private var d1: TimeInterval = 0
        private var d2: TimeInterval = 0
        private var d3: TimeInterval = 0
        private var d4: TimeInterval = 0
        private var d5: TimeInterval = 0
        private var d6: TimeInterval = 0
        private var d7: TimeInterval = 0
        private var d8: TimeInterval = 0
        var count: Int = 0
        private var head: Int = 0
        
        private subscript(index: Int) -> TimeInterval {
            get {
                switch index {
                case 0: return self.d0
                case 1: return self.d1
                case 2: return self.d2
                case 3: return self.d3
                case 4: return self.d4
                case 5: return self.d5
                case 6: return self.d6
                case 7: return self.d7
                default: return self.d8
                }
            }
            set {
                switch index {
                case 0: self.d0 = newValue
                case 1: self.d1 = newValue
                case 2: self.d2 = newValue
                case 3: self.d3 = newValue
                case 4: self.d4 = newValue
                case 5: self.d5 = newValue
                case 6: self.d6 = newValue
                case 7: self.d7 = newValue
                default: self.d8 = newValue
                }
            }
        }
        
        mutating func reset() {
            self.count = 0
            self.head = 0
        }
        
        mutating func append(_ delta: TimeInterval, limit: Int) {
            let cap = min(Self.maxSlots, limit)
            guard cap > 0 else { return }
            if self.count < cap {
                self[self.count] = delta
                self.count += 1
            } else {
                self[self.head] = delta
                self.head += 1
                if self.head >= cap { self.head = 0 }
            }
        }
        
        func median() -> TimeInterval? {
            let c = self.count
            guard c >= 2 else { return nil }
            var sorted = self
            for i in 1..<c {
                let key = sorted[i]
                var j = i - 1
                while j >= 0 && sorted[j] > key {
                    sorted[j + 1] = sorted[j]
                    j -= 1
                }
                sorted[j + 1] = key
            }
            return sorted[c / 2]
        }
    }
    
    private let lock = NSLock()
    private var _capacity: Int
    private var points: [DoubleValue?] = []
    private var head: Int = 0
    private var lastTs: Date? = nil
    private var recentDeltas = DeltaRing()
    private var writesSinceLastDelta: Int = 0
    
    public init(capacity: Int) {
        self._capacity = max(capacity, 2)
    }
    
    public var capacity: Int {
        self.lock.lock()
        defer { self.lock.unlock() }
        return self._capacity
    }
    
    public func snapshot() -> [DoubleValue?] {
        self.lock.lock()
        defer { self.lock.unlock() }
        return self.orderedPointsLocked()
    }
    
    public func append(_ value: DoubleValue) {
        var value = value
        if !value.value.isFinite {
            let ts = value.ts
            value = DoubleValue(0)
            value.ts = ts
        }
        self.lock.lock()
        defer { self.lock.unlock() }
        let n = self._capacity
        guard n > 0 else { return }
        if self.points.isEmpty {
            self.points = Array(repeating: nil, count: n)
            self.head = 0
        }
        
        var insertedGap = false
        if let lastTs = self.lastTs {
            let gap = value.ts.timeIntervalSince(lastTs)
            if gap >= 2.0, let typical = self.recentDeltas.median(), gap > typical * 1.5 {
                let missing = min(Int((gap / typical).rounded()) - 1, n - 1)
                if missing > 0 {
                    for _ in 0..<missing {
                        self.points[self.head] = nil
                        self.head = (self.head + 1) % n
                    }
                    insertedGap = true
                    self.writesSinceLastDelta += missing + 1
                    if self.writesSinceLastDelta >= n {
                        self.recentDeltas.reset()
                        self.writesSinceLastDelta = 0
                    }
                }
            }
            if !insertedGap && gap > 0 {
                self.recentDeltas.append(gap, limit: max(n - 1, 0))
                self.writesSinceLastDelta = 0
            }
        }
        
        self.points[self.head] = value
        self.head = (self.head + 1) % n
        self.lastTs = value.ts
    }
    
    fileprivate func clear() {
        self.lock.lock()
        defer { self.lock.unlock() }
        self.points.removeAll(keepingCapacity: false)
        self.head = 0
        self.lastTs = nil
        self.recentDeltas.reset()
        self.writesSinceLastDelta = 0
    }
    
    public func resize(_ capacity: Int) {
        let capacity = max(capacity, 2)
        self.lock.lock()
        defer { self.lock.unlock() }
        guard self._capacity != capacity else { return }
        self._capacity = capacity
        guard !self.points.isEmpty else { return }
        let ordered = self.orderedPointsLocked()
        if capacity < ordered.count {
            self.points = Array(ordered.suffix(capacity))
        } else {
            self.points = Array(repeating: nil, count: capacity - ordered.count) + ordered
        }
        self.head = 0
        self.rebuildDeltaStatsLocked()
    }
    
    public func setPoints(_ points: [DoubleValue]) {
        self.lock.lock()
        defer { self.lock.unlock() }
        self._capacity = points.count
        self.points = points.map { Optional($0) }
        self.head = 0
        self.rebuildDeltaStatsLocked()
    }
    
    private func orderedPointsLocked() -> [DoubleValue?] {
        let n = self._capacity
        guard n > 0 else { return [] }
        if self.points.isEmpty {
            return Array(repeating: nil, count: n)
        }
        var result: [DoubleValue?] = []
        result.reserveCapacity(n)
        for i in 0..<n {
            result.append(self.points[(self.head + i) % n])
        }
        return result
    }
    
    private func rebuildDeltaStatsLocked() {
        self.lastTs = nil
        self.recentDeltas.reset()
        self.writesSinceLastDelta = 0
        let n = self.points.count
        let limit = max(n - 1, 0)
        var prev: Date?
        for i in 0..<n {
            if let p = self.points[(self.head + i) % n] {
                if let prev {
                    let d = p.ts.timeIntervalSince(prev)
                    if d > 0 {
                        self.recentDeltas.append(d, limit: limit)
                        self.writesSinceLastDelta = 0
                    }
                }
                prev = p.ts
                self.lastTs = p.ts
            } else {
                prev = nil
                if self.lastTs != nil {
                    self.writesSinceLastDelta += 1
                }
            }
        }
    }
}

public class LineChartView: ChartView {
    private final class PlotView: NSView {
        override func draw(_ dirtyRect: NSRect) {
            super.draw(dirtyRect)
            (self.superview as? LineChartView)?.drawChart()
        }
    }
    
    private let plot = PlotView()
    private var minMaxLabel: NSTextField? = nil
    private static let xLegendFont = NSFont.systemFont(ofSize: 9, weight: .light)
    private static let xLegendSampleWidth = "00:00:00".widthOfString(usingFont: xLegendFont)
    
    private let history: LineChartData
    private var shadowPoints: [DoubleValue?] = []
    private var transparent: Bool = true
    private var gradientFill: Bool = true
    private var flipY: Bool = false
    private var minMax: Bool = false
    private var color: NSColor
    private var suffix: String
    private var toolTipFunc: ((DoubleValue) -> String)?
    private var isTooltipEnabled: Bool = true
    private var xLegend: Bool = false
    private var yLegend: Bool = false
    
    private var scale: Scale
    private var fixedScale: Double
    private var zeroValue: Double
    
    private var cursor: NSPoint? = nil
    private var stop: Bool = false
    private var lastSlideAt: CFTimeInterval = 0
    
    private var tooltipEnabledSnapshot: Bool {
        self.read { self.isTooltipEnabled }
    }
    
    public init(
        frame: NSRect = .zero,
        num: Int = 60,
        suffix: String = "%",
        color: NSColor = .controlAccentColor,
        scale: Scale = .none,
        fixedScale: Double = 1,
        zeroValue: Double = 0.01,
        animation: Bool = true,
        history: LineChartData? = nil
    ) {
        self.history = history ?? LineChartData(capacity: num)
        self.suffix = suffix
        self.color = color
        self.scale = scale
        self.fixedScale = fixedScale
        self.zeroValue = zeroValue
        
        super.init(frame: frame, queueLabel: "eu.exelban.Stats.Charts.Line")
        self.animationEnabled = animation
        
        self.plot.frame = self.bounds
        self.plot.autoresizingMask = [.width, .height]
        self.plot.wantsLayer = true
        self.addSubview(self.plot)
        
        self.addTrackingArea(NSTrackingArea(
            rect: CGRect(x: 0, y: 0, width: self.frame.width, height: self.frame.height),
            options: [
                .activeAlways,
                .mouseEnteredAndExited,
                .mouseMoved,
                .inVisibleRect
            ],
            owner: self, userInfo: nil
        ))
    }
    
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
    
    public override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        
        self.plot.needsDisplay = true
    }
    
    internal func drawChart() {
        var originalPoints: [DoubleValue?] = []
        var shadowPoints: [DoubleValue?] = []
        var transparent: Bool = true
        var gradientFill: Bool = true
        var flipY: Bool = false
        var minMax: Bool = false
        var color: NSColor = .controlAccentColor
        var suffix: String = "%"
        var toolTipFunc: ((DoubleValue) -> String)?
        var isTooltipEnabled: Bool = true
        var xLegend: Bool = false
        var yLegend: Bool = false
        var scale: Scale = .none
        var fixedScale: Double = 1
        var zeroValue: Double = 0.01
        self.read {
            originalPoints = self.history.snapshot()
            shadowPoints = self.shadowPoints
            transparent = self.transparent
            gradientFill = self.gradientFill
            flipY = self.flipY
            minMax = self.minMax
            color = self.color
            suffix = self.suffix
            toolTipFunc = self.toolTipFunc
            isTooltipEnabled = self.isTooltipEnabled
            xLegend = self.xLegend
            yLegend = self.yLegend
            scale = self.scale
            fixedScale = self.fixedScale
            zeroValue = self.zeroValue
        }
        
        let points = self.stop ? shadowPoints : originalPoints
        guard let context = NSGraphicsContext.current?.cgContext, !points.isEmpty else { return }
        context.setShouldAntialias(true)
        var maxValue: Double = 0
        for opt in points {
            if let p = opt, p.value > maxValue { maxValue = p.value }
        }
        
        let lineColor: NSColor = color
        var gradientColor: NSColor = color.withAlphaComponent(0.5)
        if !transparent {
            gradientColor = color.withAlphaComponent(0.8)
        }
        if !gradientFill {
            gradientColor = color
        }
        let gradient = gradientFill ? NSGradient(colors: [
            gradientColor.withAlphaComponent(0.5),
            gradientColor.withAlphaComponent(1.0)
        ]) : nil
        
        let offset: CGFloat = 1 / (NSScreen.main?.backingScaleFactor ?? 1)
        let xLegendHeight: CGFloat = xLegend ? 14 : 0
        let yLegendWidth: CGFloat = yLegend ? 30 : 0
        let height: CGFloat = self.frame.height - offset - xLegendHeight
        let chartWidth: CGFloat = self.frame.width - yLegendWidth
        let xRatio: CGFloat = chartWidth / CGFloat(points.count-1)
        let zero: CGFloat = flipY ? self.frame.height : xLegendHeight
        
        var lines: [[CGPoint]] = []
        var line: [CGPoint] = []
        var list: [(value: DoubleValue, point: CGPoint)] = []
        let needList = xLegend || (isTooltipEnabled && self.cursor != nil)
        
        for (i, v) in points.enumerated() {
            guard let v else {
                if !line.isEmpty {
                    lines.append(line)
                    line = []
                }
                continue
            }
            
            var y = scaleValue(scale: scale, value: v.value, maxValue: maxValue, zeroValue: zeroValue, maxHeight: height, limit: fixedScale)
            if flipY {
                y = height - y
            }
            
            let point = CGPoint(
                x: yLegendWidth + CGFloat(i) * xRatio,
                y: y + xLegendHeight
            )
            line.append(point)
            if needList {
                list.append((value: v, point: point))
            }
        }
        if !line.isEmpty {
            lines.append(line)
        }
        
        var path = NSBezierPath()
        for linePoints in lines {
            if linePoints.count == 1 {
                path = NSBezierPath(ovalIn: CGRect(x: linePoints[0].x-offset, y: linePoints[0].y-offset, width: 1, height: 1))
                lineColor.set()
                path.stroke()
                gradientColor.set()
                path.fill()
                continue
            }
            
            path = NSBezierPath()
            path.move(to: linePoints[0])
            for i in 1..<linePoints.count {
                path.line(to: linePoints[i])
            }
            lineColor.set()
            path.lineWidth = offset
            path.stroke()
            
            path = path.copy() as! NSBezierPath
            path.line(to: CGPoint(x: linePoints[linePoints.count-1].x, y: zero))
            path.line(to: CGPoint(x: linePoints[0].x, y: zero))
            path.close()
            if let gradient {
                gradient.draw(in: path, angle: 90)
            } else {
                gradientColor.set()
                path.fill()
            }
        }
        
        if minMax {
            let label: NSTextField
            if let existing = self.minMaxLabel {
                label = existing
            } else {
                label = NSTextField(labelWithString: "")
                label.font = LineChartView.xLegendFont
                self.addSubview(label)
                self.minMaxLabel = label
            }
            label.isHidden = false
            label.stringValue = toolTipFunc?(DoubleValue(maxValue)) ?? "\(Int(maxValue.rounded(toPlaces: 2) * 100))\(suffix)"
            label.textColor = self.isDarkMode ? .white : .textColor
            label.sizeToFit()
            let y = flipY ? xLegendHeight : height + xLegendHeight - label.frame.height
            label.setFrameOrigin(NSPoint(x: 0, y: y))
        } else if let label = self.minMaxLabel, !label.isHidden {
            label.isHidden = true
        }
        
        if xLegend, list.count >= 2 {
            let legendFont = LineChartView.xLegendFont
            let legendAttributes: [NSAttributedString.Key: Any] = [
                .font: legendFont,
                .foregroundColor: (self.isDarkMode ? NSColor.white : NSColor.textColor).withAlphaComponent(0.5)
            ]
            
            let sampleWidth = LineChartView.xLegendSampleWidth
            let spacing: CGFloat = 8
            let maxLabels = max(2, Int(self.frame.width / (sampleWidth + spacing)))
            let count = min(maxLabels, 5)
            let step = max(1, (list.count - 1) / (count - 1))
            var indices: [Int] = []
            for i in stride(from: 0, to: list.count - 1, by: step) {
                indices.append(i)
            }
            if indices.last != list.count - 1 {
                indices.append(list.count - 1)
            }
            
            var lastMaxX: CGFloat = -.greatestFiniteMagnitude
            for idx in indices {
                let item = list[idx]
                let str = ChartDateFormatters.timeString(from: item.value.ts)
                let textWidth = str.widthOfString(usingFont: legendFont)
                var x = item.point.x - textWidth / 2
                x = max(0, min(x, self.frame.width - textWidth))
                guard x >= lastMaxX else { continue }
                let attrStr = NSAttributedString(string: str, attributes: legendAttributes)
                attrStr.draw(with: CGRect(x: x, y: 0, width: textWidth, height: 12))
                lastMaxX = x + textWidth + spacing
            }
        }
        
        if yLegend {
            let legendFont = LineChartView.xLegendFont
            let legendAttributes: [NSAttributedString.Key: Any] = [
                .font: legendFont,
                .foregroundColor: (self.isDarkMode ? NSColor.white : NSColor.textColor).withAlphaComponent(0.5)
            ]
            
            let textHeight = legendFont.ascender - legendFont.descender
            let steps = [0, 25, 50, 75, 100]
            let spacing = (height - textHeight) / CGFloat(steps.count - 1)
            for (i, step) in steps.enumerated() {
                let textY = xLegendHeight + CGFloat(i) * spacing
                let lineY = xLegendHeight + height * CGFloat(step) / 100
                
                if xLegend {
                    let gridColor = (self.isDarkMode ? NSColor.white : NSColor.black).withAlphaComponent(0.06)
                    gridColor.setStroke()
                    let line = NSBezierPath()
                    line.move(to: CGPoint(x: yLegendWidth, y: lineY))
                    line.line(to: CGPoint(x: self.frame.width, y: lineY))
                    line.lineWidth = 1 / (NSScreen.main?.backingScaleFactor ?? 1)
                    line.stroke()
                }
                
                let label = "\(step)\(suffix)"
                let attrStr = NSAttributedString(string: label, attributes: legendAttributes)
                attrStr.draw(at: CGPoint(x: 0, y: textY))
            }
        }
        
        if isTooltipEnabled, let p = self.cursor, !list.isEmpty {
            let plotRect = CGRect(x: yLegendWidth, y: xLegendHeight, width: chartWidth, height: height)
            guard plotRect.contains(p) else { return }
            
            var over: (value: DoubleValue, point: CGPoint)?
            var overDist: CGFloat = .greatestFiniteMagnitude
            var under: (value: DoubleValue, point: CGPoint)?
            var underDist: CGFloat = .greatestFiniteMagnitude
            for item in list {
                let d = item.point.x - p.x
                if d >= 0, d < overDist { over = item; overDist = d }
                if d <= 0, -d < underDist { under = item; underDist = -d }
            }
            
            if let over, let under {
                let nearest = (overDist < underDist) ? over : under
                let vLine = NSBezierPath()
                vLine.move(to: CGPoint(x: nearest.point.x, y: xLegendHeight))
                vLine.line(to: CGPoint(x: nearest.point.x, y: height + xLegendHeight))
                
                NSColor.tertiaryLabelColor.setStroke()
                vLine.lineWidth = offset
                vLine.stroke()
                
                let dotSize: CGFloat = 6
                let path = NSBezierPath(ovalIn: CGRect(
                    x: nearest.point.x-(dotSize/2),
                    y: nearest.point.y-(dotSize/2),
                    width: dotSize,
                    height: dotSize
                ))
                NSColor.windowBackgroundColor.setFill()
                path.fill()
                lineColor.setStroke()
                path.lineWidth = 2
                path.stroke()
                
                let date = ChartDateFormatters.fullString(from: nearest.value.ts)
                let roundedValue = Int(nearest.value.value.rounded(toPlaces: 2) * 100)
                let strValue = "\(roundedValue)\(suffix)"
                let value = toolTipFunc != nil ? toolTipFunc!(nearest.value) : strValue
                drawToolTip(plotRect, nearest.point, value: value, subtitle: date)
            }
        }
    }
    
    public override func updateTrackingAreas() {
        self.trackingAreas.forEach({ self.removeTrackingArea($0) })
        if self.tooltipEnabledSnapshot {
            self.addTrackingArea(NSTrackingArea(
                rect: .zero,
                options: [
                    .activeAlways,
                    .mouseEnteredAndExited,
                    .mouseMoved,
                    .inVisibleRect
                ],
                owner: self, userInfo: nil
            ))
        }
        super.updateTrackingAreas()
    }
    
    public override func hitTest(_ point: NSPoint) -> NSView? {
        guard self.tooltipEnabledSnapshot else { return nil }
        return super.hitTest(point) == nil ? nil : self
    }
    
    public func addValue(_ value: DoubleValue) {
        self.history.append(value)
        self.historyUpdated()
    }
    
    private func slideTransition(_ dx: CGFloat, duration: CFTimeInterval) {
        guard dx != 0 else { return }
        let animation = CABasicAnimation(keyPath: "transform.translation.x")
        animation.fromValue = dx
        animation.toValue = 0
        animation.duration = duration
        animation.timingFunction = CAMediaTimingFunction(name: .linear)
        self.plot.layer?.add(animation, forKey: "slide")
    }
    
    public func historyUpdated() {
        self.onMain { [weak self] in
            guard let self, self.window?.isVisible ?? false else { return }
            let state = self.read { (n: self.history.capacity, hasLegend: self.xLegend || self.yLegend) }
            let dx = state.n > 1 ? self.bounds.width / CGFloat(state.n - 1) : 0
            guard dx >= 1, !state.hasLegend, !self.stop, self.animationsAllowed else {
                self.plot.layer?.removeAnimation(forKey: "slide")
                self.lastSlideAt = 0
                self.needsDisplay = true
                return
            }
            let now = CACurrentMediaTime()
            let dt = self.lastSlideAt == 0 ? self.animationDuration : now - self.lastSlideAt
            self.lastSlideAt = now
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            self.slideTransition(dx, duration: min(max(dt, 0.1), 1.0))
            self.plot.display()
            CATransaction.commit()
        }
    }
    
    public func addValue(_ value: Double) {
        self.addValue(DoubleValue(value))
    }
    
    public func reinit(_ num: Int = 60) {
        self.history.resize(num)
        self.onMain { [weak self] in
            self?.plot.layer?.removeAnimation(forKey: "slide")
            self?.displayIfVisible()
        }
    }
    
    public func setScale(_ newScale: Scale, fixedScale: Double = 1) {
        guard self.read({ self.scale != newScale || self.fixedScale != fixedScale }) else { return }
        self.write {
            self.scale = newScale
            self.fixedScale = fixedScale
        }
        self.displayIfVisible()
    }
    
    public func setPoints(_ newPoints: [DoubleValue]) {
        self.history.setPoints(newPoints)
        self.onMain { [weak self] in
            self?.plot.layer?.removeAnimation(forKey: "slide")
            self?.displayIfVisible()
        }
    }
    
    public func setColor(_ newColor: NSColor) {
        guard self.read({ self.color }) != newColor else { return }
        self.write { self.color = newColor }
        self.displayIfVisible()
    }
    
    public func setGradientFill(_ newValue: Bool) {
        guard self.read({ self.gradientFill }) != newValue else { return }
        self.write { self.gradientFill = newValue }
        self.displayIfVisible()
    }
    
    public func setSuffix(_ newSuffix: String) {
        guard self.read({ self.suffix }) != newSuffix else { return }
        self.write { self.suffix = newSuffix }
        self.displayIfVisible()
    }
    
    public func setTransparent(_ newValue: Bool) {
        guard self.read({ self.transparent }) != newValue else { return }
        self.write { self.transparent = newValue }
        self.displayIfVisible()
    }
    
    public func setFlipY(_ newValue: Bool) {
        guard self.read({ self.flipY }) != newValue else { return }
        self.write { self.flipY = newValue }
        self.displayIfVisible()
    }
    
    public func setMinMax(_ newValue: Bool) {
        guard self.read({ self.minMax }) != newValue else { return }
        self.write { self.minMax = newValue }
        self.displayIfVisible()
    }
    
    public func setToolTipFunc(_ newValue: ((DoubleValue) -> String)?) {
        self.write { self.toolTipFunc = newValue }
    }
    
    public func setTooltipEnabled(_ newValue: Bool) {
        self.write { self.isTooltipEnabled = newValue }
        self.updateTrackingAreas()
    }
    
    public func setLegend(x: Bool, y: Bool) {
        self.write {
            self.xLegend = x
            self.yLegend = y
        }
        self.onMain { [weak self] in
            self?.plot.layer?.removeAnimation(forKey: "slide")
            self?.lastSlideAt = 0
            self?.displayIfVisible()
        }
    }
    
    public override func mouseEntered(with event: NSEvent) {
        guard self.tooltipEnabledSnapshot else { return }
        self.cursor = self.convert(event.locationInWindow, from: nil)
        self.needsDisplay = true
    }
    
    public override func mouseMoved(with event: NSEvent) {
        guard self.tooltipEnabledSnapshot else { return }
        self.cursor = self.convert(event.locationInWindow, from: nil)
        self.needsDisplay = true
    }
    
    public override func mouseDragged(with event: NSEvent) {
        guard self.tooltipEnabledSnapshot else { return }
        self.cursor = self.convert(event.locationInWindow, from: nil)
        self.needsDisplay = true
    }
    
    public override func mouseExited(with event: NSEvent) {
        guard self.tooltipEnabledSnapshot else { return }
        self.cursor = nil
        self.needsDisplay = true
    }
    
    public override func mouseDown(with: NSEvent) {
        guard self.tooltipEnabledSnapshot else { return }
        self.write { self.shadowPoints = self.history.snapshot() }
        self.stop = true
    }
    
    public override func mouseUp(with: NSEvent) {
        guard self.tooltipEnabledSnapshot else { return }
        self.stop = false
    }
}

public final class NetworkChartData {
    fileprivate let input: LineChartData
    fileprivate let output: LineChartData
    
    public init(capacity: Int) {
        self.input = LineChartData(capacity: capacity)
        self.output = LineChartData(capacity: capacity)
    }
    
    public func append(upload: Double, download: Double, at date: Date = Date()) {
        self.input.append(DoubleValue(download, at: date))
        self.output.append(DoubleValue(upload, at: date))
    }
    
    public func clear() {
        self.input.clear()
        self.output.clear()
    }
    
    public func resize(_ capacity: Int) {
        self.input.resize(capacity)
        self.output.resize(capacity)
    }
}

public class NetworkChartView: ChartView {
    private var base: DataSizeBase = .byte
    private var speedUnit: String = NetworkSpeedUnitAuto
    
    private var reversedOrder: Bool
    
    private var inChart: LineChartView
    private var outChart: LineChartView
    
    public init(
        frame: NSRect = .zero,
        num: Int,
        minMax: Bool = true,
        reversedOrder: Bool = false,
        outColor: NSColor = .systemRed,
        inColor: NSColor = .systemBlue,
        scale: Scale = .none,
        fixedScale: Double = 1,
        animation: Bool = true,
        history: NetworkChartData? = nil
    ) {
        self.reversedOrder = reversedOrder
        
        let safeHeight = max(frame.height, 2)
        let topFrame = NSRect(x: frame.origin.x, y: safeHeight/2, width: frame.width, height: safeHeight/2)
        let bottomFrame = NSRect(x: frame.origin.x, y: 0, width: frame.width, height: safeHeight/2)
        let inFrame = self.reversedOrder ? topFrame : bottomFrame
        let outFrame = self.reversedOrder ? bottomFrame : topFrame
        self.inChart = LineChartView(frame: inFrame, num: num, color: inColor, scale: scale, fixedScale: fixedScale, zeroValue: 256.0, animation: animation, history: history?.input)
        self.outChart = LineChartView(frame: outFrame, num: num, color: outColor, scale: scale, fixedScale: fixedScale, zeroValue: 256.0, animation: animation, history: history?.output)
        
        super.init(frame: frame, queueLabel: "eu.exelban.Stats.Charts.Network")
        
        self.inChart.setMinMax(minMax)
        self.outChart.setMinMax(minMax)
        
        self.inChart.setFlipY(!self.reversedOrder)
        self.outChart.setFlipY(self.reversedOrder)
        
        let tooltip: (DoubleValue) -> String = { [weak self] v in
            let base: DataSizeBase = self?.read { self?.base ?? .byte } ?? .byte
            let speedUnit: String = self?.read { self?.speedUnit ?? NetworkSpeedUnitAuto } ?? NetworkSpeedUnitAuto
            return Units(bytes: Int64(v.value)).getReadableSpeed(base: base, unit: speedUnit)
        }
        self.inChart.setToolTipFunc(tooltip)
        self.outChart.setToolTipFunc(tooltip)
        
        self.addSubview(self.inChart)
        self.addSubview(self.outChart)
    }
    
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
    
    public func setBase(_ newBase: DataSizeBase) {
        self.write { self.base = newBase }
    }
    
    public func setSpeedUnit(_ newUnit: String) {
        self.write { self.speedUnit = newUnit }
    }
    
    public func addValue(upload: Double, download: Double, at date: Date = Date()) {
        self.inChart.addValue(DoubleValue(download, at: date))
        self.outChart.addValue(DoubleValue(upload, at: date))
    }
    
    public func historyUpdated() {
        self.inChart.historyUpdated()
        self.outChart.historyUpdated()
    }
    
    public func reinit(_ num: Int = 60) {
        self.inChart.reinit(num)
        self.outChart.reinit(num)
    }
    
    public func setScale(_ newScale: Scale, _ fixedScale: Double = 1) {
        self.inChart.setScale(newScale, fixedScale: fixedScale)
        self.outChart.setScale(newScale, fixedScale: fixedScale)
    }
    
    public override func setAnimation(_ enabled: Bool) {
        self.inChart.setAnimation(enabled)
        self.outChart.setAnimation(enabled)
    }
    
    public func setReverseOrder(_ newValue: Bool) {
        guard self.reversedOrder != newValue else { return }
        self.reversedOrder = newValue
        
        self.inChart.setFlipY(!self.reversedOrder)
        self.outChart.setFlipY(self.reversedOrder)
        
        let safeHeight = max(self.frame.height, 2)
        let topFrame = CGPoint(x: 0, y: safeHeight/2)
        let bottomFrame = CGPoint(x: 0, y: 0)
        self.inChart.setFrameOrigin(self.reversedOrder ? topFrame : bottomFrame)
        self.outChart.setFrameOrigin(self.reversedOrder ? bottomFrame : topFrame)
        
        self.inChart.display()
        self.outChart.display()
    }
    
    public func setColors(in inColor: NSColor? = nil, out outColor: NSColor? = nil) {
        if let inColor {
            self.inChart.setColor(inColor)
        }
        if let outColor {
            self.outChart.setColor(outColor)
        }
    }
    
    public func setTooltipState(_ newState: Bool) {
        self.inChart.setTooltipEnabled(newState)
        self.outChart.setTooltipEnabled(newState)
    }
    
    public func setLegend(x: Bool, y: Bool) {
        self.inChart.setLegend(x: x, y: y)
    }
    
    public override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        
        let safeHeight = max(newSize.height, 2)
        let halfHeight = safeHeight/2
        let topFrame = NSRect(x: 0, y: halfHeight, width: newSize.width, height: halfHeight)
        let bottomFrame = NSRect(x: 0, y: 0, width: newSize.width, height: halfHeight)
        
        self.inChart.frame = self.reversedOrder ? topFrame : bottomFrame
        self.outChart.frame = self.reversedOrder ? bottomFrame : topFrame
    }
}

public class PieChartView: ChartView {
    private var filled: Bool
    private var drawValue: Bool
    private var lineCap: CGLineCap
    private let lineWidth: CGFloat
    private var segments: [ColorValue]
    
    private var nonActiveSegmentColor: NSColor = NSColor.lightGray
    private var value: Double? = nil
    private var maxValue: Double = 1
    private var text: String? = nil
    private var color: NSColor = NSColor.systemBlue
    
    public init(
        frame: NSRect = .zero,
        segments: [ColorValue] = [],
        filled: Bool = false,
        drawValue: Bool = false,
        animation: Bool = true,
        lineCap: CGLineCap = .round,
        lineWidth: CGFloat = 7
    ) {
        self.filled = filled
        self.drawValue = drawValue
        self.segments = segments
        self.lineCap = lineCap
        self.lineWidth = lineWidth
        
        super.init(frame: frame, queueLabel: "eu.exelban.Stats.Charts.Pie")
        self.animationEnabled = animation
        
        self.setAccessibilityElement(true)
    }
    
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
    
    public override func draw(_ rect: CGRect) {
        var filled: Bool = false
        var drawValue: Bool = false
        var nonActiveSegmentColor: NSColor = NSColor.lightGray
        var value: Double? = nil
        var text: String? = nil
        var segments: [ColorValue] = []
        var color: NSColor = NSColor.systemBlue
        var lineCap: CGLineCap = .butt
        self.read {
            filled = self.filled
            drawValue = self.drawValue
            nonActiveSegmentColor = self.nonActiveSegmentColor
            value = self.value
            text = self.text
            segments = self.segments
            color = self.color
            lineCap = self.lineCap
        }
        
        let maxWidth = min(self.frame.width, self.frame.height) / 2
        let arcWidth = filled ? maxWidth : min(max(self.lineWidth, 0), maxWidth)
        let fullCircle: CGFloat = 2 * CGFloat.pi
        if segments.isEmpty {
            segments = [ColorValue(value ?? 0, color: color)]
        }
        
        let totalAmount = segments.reduce(0) { $0 + $1.value }
        if totalAmount < 1 {
            segments.append(ColorValue(Double(1-totalAmount), color: nonActiveSegmentColor.withAlphaComponent(0.5)))
        }
        
        let centerPoint = CGPoint(x: self.frame.width/2, y: self.frame.height/2)
        let radius = (min(self.frame.width, self.frame.height) - arcWidth) / 2
        
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        context.setShouldAntialias(true)
        
        context.setLineWidth(arcWidth)
        context.setLineCap(lineCap)
        
        let startAngle: CGFloat = CGFloat.pi/2
        var previousAngle = startAngle
        
        for segment in segments.reversed() {
            let currentAngle: CGFloat = previousAngle + (CGFloat(segment.value) * fullCircle)
            
            if let color = segment.color {
                context.setStrokeColor(color.cgColor)
            }
            context.addArc(center: centerPoint, radius: radius, startAngle: previousAngle, endAngle: currentAngle, clockwise: false)
            context.strokePath()
            
            previousAngle = currentAngle
        }
        
        if let text = text {
            let style = NSMutableParagraphStyle()
            style.alignment = .center
            let stringAttributes = [
                NSAttributedString.Key.font: NSFont.systemFont(ofSize: 10, weight: .regular),
                NSAttributedString.Key.foregroundColor: self.isDarkMode ? NSColor.white : NSColor.textColor,
                NSAttributedString.Key.paragraphStyle: style
            ]
            
            let width: CGFloat = text.widthOfString(usingFont: NSFont.systemFont(ofSize: 10))
            let rect = CGRect(x: ((self.frame.width-width)/2)-0.5, y: (self.frame.height-6)/2, width: width, height: 13)
            let str = NSAttributedString.init(string: text, attributes: stringAttributes)
            str.draw(with: rect)
        } else if let value = value, drawValue {
            let diameter = min(self.bounds.width, self.bounds.height)
            let fontSize = diameter > 60 ? min(18, 15 + (diameter - 60) / 12) : 15 * pow(diameter / 60, 1.7)
            let font = NSFont.systemFont(ofSize: fontSize, weight: diameter >= 80 ? .medium : .regular)
            let stringAttributes = [
                NSAttributedString.Key.font: font,
                NSAttributedString.Key.foregroundColor: self.isDarkMode ? NSColor.white : NSColor.textColor,
                NSAttributedString.Key.paragraphStyle: NSMutableParagraphStyle()
            ]
            
            let percentage = "\(Int(value.rounded(toPlaces: 2) * 100))%"
            let str = NSAttributedString.init(string: percentage, attributes: stringAttributes)
            let size = str.size()
            str.draw(at: CGPoint(x: centerPoint.x - size.width/2, y: centerPoint.y - size.height/2))
        }
    }
    
    public func setValue(_ value: Double) {
        let sanitized = value.isFinite ? value : 0
        self.write {
            if sanitized > 1 {
                if sanitized > self.maxValue {
                    self.maxValue = sanitized
                }
                self.value = sanitized / self.maxValue
            } else {
                self.value = sanitized
            }
        }
        self.fadeOrDisplay()
    }
    
    public func setText(_ value: String) {
        self.write { self.text = value }
        self.displayIfVisible()
    }
    
    public func setSegments(_ segments: [ColorValue]) {
        self.write { self.segments = segments }
        self.fadeOrDisplay()
    }
    
    public func setNonActiveSegmentColor(_ newColor: NSColor) {
        self.write {
            guard self.nonActiveSegmentColor != newColor else { return }
            self.nonActiveSegmentColor = newColor
        }
        self.displayIfVisible()
    }
}

public class TachometerGraphView: ChartView {
    private var filled: Bool
    private var segments: [ColorValue]
    
    public init(frame: NSRect = .zero, segments: [ColorValue], filled: Bool = true, animation: Bool = true) {
        self.filled = filled
        self.segments = segments
        
        super.init(frame: frame, queueLabel: "eu.exelban.Stats.Charts.Tachometer")
        self.animationEnabled = animation
    }
    
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
    
    public override func draw(_ rect: CGRect) {
        var filled: Bool = false
        var segments: [ColorValue] = []
        self.read {
            filled = self.filled
            segments = self.segments
        }
        
        let arcWidth: CGFloat = filled ? min(self.frame.width, self.frame.height) / 2 : 7
        let totalAmount = segments.reduce(0) { $0 + $1.value }
        if totalAmount < 1 {
            segments.append(ColorValue(Double(1-totalAmount), color: NSColor.lightGray.withAlphaComponent(0.5)))
        }
        
        let centerPoint = CGPoint(x: self.frame.width/2, y: self.frame.height/2)
        let radius = (min(self.frame.width, self.frame.height) - arcWidth) / 2
        
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        context.setShouldAntialias(true)
        context.setLineWidth(arcWidth)
        context.setLineCap(.butt)
        
        context.translateBy(x: self.frame.width, y: -4)
        context.scaleBy(x: -1, y: 1)
        
        let startAngle: CGFloat = 0
        let endCircle: CGFloat = CGFloat.pi
        var previousAngle = startAngle
        
        for segment in segments {
            let currentAngle: CGFloat = previousAngle + (CGFloat(segment.value) * endCircle)
            
            if let color = segment.color {
                context.setStrokeColor(color.cgColor)
            }
            context.addArc(center: centerPoint, radius: radius, startAngle: previousAngle, endAngle: currentAngle, clockwise: false)
            context.strokePath()
            
            previousAngle = currentAngle
        }
    }
    
    internal func setSegments(_ segments: [ColorValue]) {
        self.write { self.segments = segments }
        self.fadeOrDisplay()
    }
}

public class GaugeChartView: ChartView {
    private var segments: [ColorValue]
    private var activeSegment: Int? = nil
    private var title: String? = nil
    
    public init(frame: NSRect = .zero, segments: [ColorValue], title: String? = nil, animation: Bool = true) {
        self.segments = segments
        self.title = title
        
        super.init(frame: frame, queueLabel: "eu.exelban.Stats.Charts.Gauge")
        self.animationEnabled = animation
        
        self.setAccessibilityElement(true)
    }
    
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
    
    public override func draw(_ rect: CGRect) {
        var segments: [ColorValue] = []
        var activeSegment: Int? = nil
        var title: String? = nil
        self.read {
            segments = self.segments
            activeSegment = self.activeSegment
            title = self.title
        }
        guard let context = NSGraphicsContext.current?.cgContext, !segments.isEmpty else { return }
        context.setShouldAntialias(true)
        
        let labelHeight: CGFloat = title != nil ? 13 : 0
        let arcWidth: CGFloat = 6
        let bottomPadding: CGFloat = labelHeight + 1
        let centerPoint = CGPoint(x: self.frame.width/2, y: bottomPadding)
        let availableHeight = self.frame.height - bottomPadding
        let radius = min(self.frame.width/2, availableHeight) - arcWidth/2 - 1
        
        let total = segments.reduce(0) { $0 + $1.value }
        let count = segments.count
        let gap: CGFloat = count > 1 ? 0.025 * CGFloat.pi : 0
        let drawSpan = CGFloat.pi - gap * CGFloat(count - 1)
        
        var ranges: [(start: CGFloat, end: CGFloat)] = []
        var previousAngle = CGFloat.pi
        for segment in segments {
            let frac: CGFloat = total > 0 ? CGFloat(segment.value)/CGFloat(total) : 0
            let currentAngle = previousAngle - frac * drawSpan
            ranges.append((previousAngle, currentAngle))
            previousAngle = currentAngle - gap
        }
        
        context.setLineWidth(arcWidth)
        context.setLineCap(.round)
        
        for i in 0..<segments.count {
            if let color = segments[i].color {
                context.setStrokeColor(color.cgColor)
            }
            context.addArc(center: centerPoint, radius: radius, startAngle: ranges[i].start, endAngle: ranges[i].end, clockwise: true)
            context.strokePath()
        }
        
        if let activeSegment, activeSegment >= 0, activeSegment < ranges.count {
            let range = ranges[activeSegment]
            let needleAngle = (range.start + range.end) / 2
            let needleEndSize: CGFloat = 2
            let needleLength = radius - arcWidth/2 - 1
            
            let tip = CGPoint(
                x: centerPoint.x + needleLength * cos(needleAngle),
                y: centerPoint.y + needleLength * sin(needleAngle)
            )
            let perpAngle = needleAngle + CGFloat.pi/2
            let base1 = CGPoint(
                x: centerPoint.x + needleEndSize * cos(perpAngle),
                y: centerPoint.y + needleEndSize * sin(perpAngle)
            )
            let base2 = CGPoint(
                x: centerPoint.x - needleEndSize * cos(perpAngle),
                y: centerPoint.y - needleEndSize * sin(perpAngle)
            )
            
            let needlePath = NSBezierPath()
            needlePath.move(to: tip)
            needlePath.line(to: base1)
            needlePath.line(to: base2)
            needlePath.close()
            
            let needleCirclePath = NSBezierPath(
                roundedRect: NSRect(
                    x: centerPoint.x - needleEndSize,
                    y: centerPoint.y - needleEndSize,
                    width: needleEndSize * 2,
                    height: needleEndSize * 2
                ),
                xRadius: needleEndSize * 2,
                yRadius: needleEndSize * 2
            )
            needleCirclePath.close()
            
            NSColor.systemBlue.setFill()
            needlePath.fill()
            needleCirclePath.fill()
        }
        
        if let title {
            let style = NSMutableParagraphStyle()
            style.alignment = .center
            let stringAttributes = [
                NSAttributedString.Key.font: NSFont.systemFont(ofSize: 10, weight: .medium),
                NSAttributedString.Key.foregroundColor: self.isDarkMode ? NSColor.white : NSColor.textColor,
                NSAttributedString.Key.paragraphStyle: style
            ]
            let str = NSAttributedString(string: title, attributes: stringAttributes)
            let size = str.size()
            str.draw(with: CGRect(x: 0, y: 0, width: self.frame.width, height: size.height))
        }
    }
    
    public func setActiveSegment(_ index: Int) {
        self.write { self.activeSegment = index }
        self.fadeOrDisplay()
    }
    
    public func setTitle(_ value: String) {
        self.write {
            guard self.title != value else { return }
            self.title = value
        }
        self.displayIfVisible()
    }
    
    public func setSegments(_ segments: [ColorValue]) {
        self.write { self.segments = segments }
        self.fadeOrDisplay()
    }
}

public class ColumnChartView: ChartView {
    private var values: [ColorValue] = []
    private var cursor: CGPoint? = nil
    
    public init(frame: NSRect = NSRect.zero, num: Int, animation: Bool = true) {
        super.init(frame: frame, queueLabel: "eu.exelban.Stats.Charts.Column")
        self.animationEnabled = animation
        self.values = Array(repeating: ColorValue(0, color: .controlAccentColor), count: num)
        
        self.addTrackingArea(NSTrackingArea(
            rect: CGRect(x: 0, y: 0, width: self.frame.width, height: self.frame.height),
            options: [
                .activeAlways,
                .mouseEnteredAndExited,
                .mouseMoved,
                .inVisibleRect
            ],
            owner: self, userInfo: nil
        ))
    }
    
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
    
    public override func draw(_ dirtyRect: NSRect) {
        var values: [ColorValue] = []
        self.read {
            values = self.values
        }
        
        guard !values.isEmpty else { return }
        
        let spacing: CGFloat = 2
        let count: CGFloat = CGFloat(values.count)
        guard count > 0, self.frame.width > 0, self.frame.height > 0 else { return }
        
        let partitionSize: CGSize = CGSize(width: (self.frame.width - (count*spacing)) / count, height: self.frame.height)
        let radius: CGFloat = min(3, partitionSize.width/2)
        
        var list: [(value: Double, path: NSBezierPath)] = []
        var x: CGFloat = 0
        for i in 0..<values.count {
            let track = NSBezierPath(
                roundedRect: NSRect(x: x, y: 0, width: partitionSize.width, height: partitionSize.height),
                xRadius: radius, yRadius: radius
            )
            NSColor.underPageBackgroundColor.withAlphaComponent(0.75).setFill()
            track.fill()
            track.close()
            
            let value = values[i]
            let color = value.color ?? .controlAccentColor
            let h = min(max(0, CGFloat(value.value) * partitionSize.height), partitionSize.height)
            
            if h > 0 {
                let fill = NSBezierPath(
                    roundedRect: NSRect(x: x, y: 0, width: partitionSize.width, height: h),
                    xRadius: radius, yRadius: radius
                )
                if let gradient = NSGradient(colors: [
                    color.withAlphaComponent(0.5),
                    color.withAlphaComponent(1.0)
                ]) {
                    gradient.draw(in: fill, angle: 90)
                } else {
                    color.setFill()
                    fill.fill()
                }
                fill.close()
            }
            
            x += partitionSize.width + spacing
            list.append((value: value.value, path: track))
        }
        
        if let p = self.cursor {
            let matchingBlock = list.first(where: { $0.path.contains(p) })
            if let block = matchingBlock {
                let value = "\(Int(block.value.rounded(toPlaces: 2) * 100))%"
                drawToolTip(self.bounds, p, value: value)
            }
        }
    }
    
    public func setValues(_ values: [ColorValue]) {
        self.write { self.values = sanitized(values) }
        self.fadeOrDisplay()
    }
    
    public override func mouseEntered(with event: NSEvent) {
        self.cursor = self.convert(event.locationInWindow, from: nil)
        self.needsDisplay = true
    }
    public override func mouseMoved(with event: NSEvent) {
        self.cursor = self.convert(event.locationInWindow, from: nil)
        self.needsDisplay = true
    }
    public override func mouseDragged(with event: NSEvent) {
        self.cursor = self.convert(event.locationInWindow, from: nil)
        self.needsDisplay = true
    }
    public override func mouseExited(with event: NSEvent) {
        self.cursor = nil
        self.needsDisplay = true
    }
    
    public override func updateTrackingAreas() {
        self.trackingAreas.forEach({ self.removeTrackingArea($0) })
        self.addTrackingArea(NSTrackingArea(
            rect: .zero,
            options: [
                .activeAlways,
                .mouseEnteredAndExited,
                .mouseMoved,
                .inVisibleRect
            ],
            owner: self, userInfo: nil
        ))
        super.updateTrackingAreas()
    }
}

public final class BatteryChartData {
    private let lock = NSLock()
    fileprivate struct Sample {
        let ts: Date
        let value: Double
        let charging: Bool
        let connected: Bool
    }
    
    fileprivate let duration: TimeInterval = 10*60
    private let sampleLifetime: TimeInterval = 10
    private var points: [Sample] = []
    
    public init() {}
    
    public func append(_ value: Double, charging: Bool, connected: Bool, at date: Date = Date()) {
        guard value.isFinite, date.timeIntervalSince1970.isFinite else { return }
        let sample = Sample(ts: date, value: min(max(value, 0), 1), charging: connected && charging, connected: connected)
        self.lock.lock()
        defer { self.lock.unlock() }
        let cutoff = date.addingTimeInterval(-self.duration-self.sampleLifetime)
        self.points.removeAll{ $0.ts < cutoff || $0.ts.timeIntervalSinceReferenceDate >= date.timeIntervalSinceReferenceDate }
        self.points.append(sample)
    }
    
    fileprivate func history(at date: Date) -> [(sample: Sample, end: Date)] {
        self.lock.lock()
        defer { self.lock.unlock() }
        let points = self.points.filter{ $0.ts.timeIntervalSinceReferenceDate <= date.timeIntervalSinceReferenceDate }
        let cutoff = date.addingTimeInterval(-self.duration)
        return points.enumerated().compactMap { (index, sample) in
            let next = index+1 < points.count ? points[index+1].ts : date
            let end = min(next, sample.ts.addingTimeInterval(self.sampleLifetime))
            guard end.timeIntervalSinceReferenceDate >= cutoff.timeIntervalSinceReferenceDate else { return nil }
            return (sample, end)
        }
    }
    
}

public class BatteryChartView: ChartView {
    private let history: BatteryChartData
    private var cursor: CGPoint? = nil
    
    public init(frame: NSRect = .zero, history: BatteryChartData = BatteryChartData()) {
        self.history = history
        super.init(frame: frame, queueLabel: "eu.exelban.Stats.Charts.Battery")
    }
    
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
    
    public func historyUpdated() {
        self.displayIfVisible()
    }
    
    public func addValue(_ value: Double, charging: Bool, connected: Bool, at date: Date = Date()) {
        self.history.append(value, charging: charging, connected: connected, at: date)
        self.displayIfVisible()
    }
    
    public override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        
        let plot = NSRect(x: 6, y: 6, width: self.bounds.width-12, height: self.bounds.height-12)
        guard plot.width > 0, plot.height > 0 else { return }
        let now = Date()
        let start = now.addingTimeInterval(-self.history.duration)
        let history = self.history.history(at: now)
        
        func x(_ date: Date) -> CGFloat {
            plot.minX + CGFloat(max(0, min(date.timeIntervalSince(start)/self.history.duration, 1))) * plot.width
        }
        
        var periods: [(start: Date, end: Date)] = []
        for (sample, end) in history where sample.charging && end > sample.ts {
            if let last = periods.last, last.end == sample.ts {
                periods[periods.count-1].end = end
            } else {
                periods.append((sample.ts, end))
            }
        }
        for period in periods {
            let width = x(period.end)-x(period.start)
            NSColor.systemGreen.withAlphaComponent(0.15).setFill()
            NSBezierPath(rect: NSRect(x: x(period.start), y: plot.minY, width: width, height: plot.height)).fill()
        }
        
        let count = 60
        let step = plot.width / CGFloat(count)
        NSColor.systemGray.withAlphaComponent(0.1).setFill()
        for index in 0..<count {
            let rect = NSRect(x: plot.minX + CGFloat(index)*step + 0.5, y: plot.minY, width: max(0.5, step-1), height: plot.height)
            NSBezierPath(roundedRect: rect, xRadius: rect.width/2, yRadius: rect.width/2).fill()
        }
        
        var columns: [BatteryChartData.Sample?] = Array(repeating: nil, count: count)
        for (sample, _) in history where sample.ts.timeIntervalSinceReferenceDate >= start.timeIntervalSinceReferenceDate {
            let index = min(count-1, Int(sample.ts.timeIntervalSince(start)/self.history.duration * Double(count)))
            columns[index] = sample
        }
        NSColor.systemGreen.setFill()
        for (index, sample) in columns.enumerated() {
            guard let sample, sample.value > 0 else { continue }
            let rect = NSRect(x: plot.minX + CGFloat(index)*step + 0.5, y: plot.minY, width: max(0.5, step-1), height: plot.height*sample.value)
            NSBezierPath(roundedRect: rect, xRadius: rect.width/2, yRadius: min(rect.width/2, rect.height/2)).fill()
        }
        
        if let cursor = self.cursor, cursor.x >= plot.minX, cursor.x < plot.maxX {
            let index = Int((cursor.x-plot.minX)/step)
            if let sample = columns[index] {
                let status = sample.charging ? "Charging" : (sample.connected ? "Plugged in" : "On battery")
                drawToolTip(self.bounds, cursor, value: "\(Int((sample.value*100).rounded()))% · \(localizedString(status))", subtitle: ChartDateFormatters.timeString(from: sample.ts))
            }
        }
    }
    
    public override func mouseEntered(with event: NSEvent) {
        self.cursor = self.convert(event.locationInWindow, from: nil)
        self.needsDisplay = true
    }
    public override func mouseMoved(with event: NSEvent) {
        self.cursor = self.convert(event.locationInWindow, from: nil)
        self.needsDisplay = true
    }
    public override func mouseExited(with event: NSEvent) {
        self.cursor = nil
        self.needsDisplay = true
    }
    
    public override func updateTrackingAreas() {
        self.trackingAreas.forEach({ self.removeTrackingArea($0) })
        self.addTrackingArea(NSTrackingArea(
            rect: .zero,
            options: [.activeAlways, .mouseEnteredAndExited, .mouseMoved, .inVisibleRect],
            owner: self, userInfo: nil
        ))
        super.updateTrackingAreas()
    }
}

public final class GridChartData {
    private let lock = NSLock()
    private var values: [DoubleValue?]
    
    public init(capacity: Int) {
        self.values = Array(repeating: nil, count: max(capacity, 1))
    }
    
    public func snapshot() -> [DoubleValue?] {
        self.lock.lock()
        defer { self.lock.unlock() }
        return self.values
    }
    
    public func append(_ value: Bool, at date: Date = Date()) {
        self.lock.lock()
        defer { self.lock.unlock() }
        self.values.removeFirst()
        self.values.append(DoubleValue(value ? 1 : 0, at: date))
    }
}

public class GridChartView: ChartView {
    private let okColor: NSColor = .systemGreen
    private let notOkColor: NSColor = .systemRed
    private let inactiveColor: NSColor = .underPageBackgroundColor.withAlphaComponent(0.4)
    
    private let history: GridChartData
    private let grid: (rows: Int, columns: Int)
    
    private var cursor: NSPoint? = nil
    
    public init(frame: NSRect = .zero, grid: (rows: Int, columns: Int), history: GridChartData? = nil) {
        self.history = history ?? GridChartData(capacity: grid.rows * grid.columns)
        self.grid = grid
        super.init(frame: frame, queueLabel: "eu.exelban.Stats.Charts.Grid")
        
        self.addTrackingArea(NSTrackingArea(
            rect: CGRect(x: 0, y: 0, width: self.frame.width, height: self.frame.height),
            options: [.activeAlways, .mouseEnteredAndExited, .mouseMoved, .inVisibleRect],
            owner: self, userInfo: nil
        ))
    }
    
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
    
    public override func draw(_ dirtyRect: NSRect) {
        var grid: (rows: Int, columns: Int) = (0, 0)
        var values: [DoubleValue?] = []
        self.read {
            grid = self.grid
            values = self.history.snapshot()
        }
        
        let spacing: CGFloat = 2
        let size: CGSize = CGSize(
            width: (self.frame.width - ((CGFloat(grid.rows)-1) * spacing)) / CGFloat(grid.rows),
            height: (self.frame.height - ((CGFloat(grid.columns)-1) * spacing)) / CGFloat(grid.columns)
        )
        var origin: CGPoint = CGPoint(x: 0, y: (size.height + spacing) * CGFloat(grid.columns - 1))
        
        let cursor = self.cursor
        var hovered: DoubleValue? = nil
        
        var i: Int = 0
        for _ in 0..<grid.columns {
            for _ in 0..<grid.rows {
                let rect = NSRect(origin: origin, size: size)
                let box = NSBezierPath(roundedRect: rect, xRadius: 1, yRadius: 1)
                (values[i].map { $0.value > 0 ? self.okColor : self.notOkColor } ?? self.inactiveColor).setFill()
                box.fill()
                box.close()
                if let c = cursor, rect.contains(c), let v = values[i] {
                    hovered = v
                }
                i += 1
                origin.x += size.width + spacing
            }
            origin.x = 0
            origin.y -= size.height + spacing
        }
        
        if let v = hovered, let c = cursor {
            let text = ChartDateFormatters.timeString(from: v.ts)
            drawToolTip(self.bounds, c, value: text)
        }
    }
    
    public func historyUpdated() {
        self.displayIfVisible()
    }
    
    public func addValue(_ value: Bool, at date: Date = Date()) {
        self.history.append(value, at: date)
        self.displayIfVisible()
    }
    
    public override func mouseEntered(with event: NSEvent) {
        self.cursor = self.convert(event.locationInWindow, from: nil)
        self.needsDisplay = true
    }
    
    public override func mouseMoved(with event: NSEvent) {
        self.cursor = self.convert(event.locationInWindow, from: nil)
        self.needsDisplay = true
    }
    
    public override func mouseExited(with event: NSEvent) {
        self.cursor = nil
        self.needsDisplay = true
    }
    
    public override func updateTrackingAreas() {
        self.trackingAreas.forEach({ self.removeTrackingArea($0) })
        self.addTrackingArea(NSTrackingArea(
            rect: CGRect(x: 0, y: 0, width: self.frame.width, height: self.frame.height),
            options: [.activeAlways, .mouseEnteredAndExited, .mouseMoved, .inVisibleRect],
            owner: self, userInfo: nil
        ))
        super.updateTrackingAreas()
    }
}

public class BarChartView: ChartView {
    private var values: [ColorValue] = []
    
    private var size: CGFloat?
    private var horizontal: Bool
    
    public init(frame: NSRect = NSRect.zero, size: CGFloat? = nil, horizontal: Bool = false, animation: Bool = true) {
        self.size = size
        self.horizontal = horizontal
        
        super.init(frame: frame, queueLabel: "eu.exelban.Stats.Charts.Bar")
        self.animationEnabled = animation
    }
    
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
    
    public override func draw(_ dirtyRect: NSRect) {
        var widthHeight: CGFloat? = nil
        var isHorizontal: Bool = false
        var values: [ColorValue] = []
        self.read {
            widthHeight = self.size
            isHorizontal = self.horizontal
            values = self.values
        }
        
        let totalValue = values.reduce(0) { $0 + $1.value }
        if totalValue < 1 {
            values.append(ColorValue(1 - totalValue, color: NSColor.lightGray.withAlphaComponent(0.25)))
        }
        
        let barSize = widthHeight ?? (isHorizontal ? self.frame.height : self.frame.width)
        let adjustedTotal = values.reduce(0) { $0 + $1.value }
        guard adjustedTotal > 0 else { return }
        
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        
        let barRect: NSRect = isHorizontal
            ? NSRect(x: 0, y: (self.frame.height - barSize) / 2, width: self.frame.width, height: barSize)
            : NSRect(x: (self.frame.width - barSize) / 2, y: 0, width: barSize, height: self.frame.height)
        let clipPath = NSBezierPath(roundedRect: barRect, xRadius: 3, yRadius: 3)
        
        context.saveGState()
        clipPath.addClip()
        
        var offset: CGFloat = 0
        
        for value in values {
            let color = value.color ?? .controlAccentColor
            let segmentLength = CGFloat(value.value / adjustedTotal) * (isHorizontal ? self.frame.width : self.frame.height)
            
            let rect: NSRect = isHorizontal
                ? NSRect(x: offset, y: (self.frame.height - barSize) / 2, width: segmentLength, height: barSize)
                : NSRect(x: (self.frame.width - barSize) / 2, y: offset, width: barSize, height: segmentLength)
                
            let path = NSBezierPath(rect: rect)
            color.setFill()
            path.fill()
            
            offset += segmentLength
        }
        
        context.restoreGState()
    }
    
    public func setValue(_ values: ColorValue) {
        self.write { self.values = [values] }
        self.fadeOrDisplay()
    }
    
    public func setValues(_ values: [ColorValue]) {
        self.write { self.values = sanitized(values) }
        self.fadeOrDisplay()
    }
}
