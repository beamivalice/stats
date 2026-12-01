//
//  Mini.swift
//  Kit
//
//  Created by Serhiy Mytrovtsiy on 10/04/2020.
//  Using Swift 5.0.
//  Running on macOS 10.15.
//
//  Copyright © 2020 Serhiy Mytrovtsiy. All rights reserved.
//

import Cocoa
import CoreText

public class Mini: WidgetWrapper {
    private static let labelFont = NSFont.systemFont(ofSize: 7, weight: .light)
    private static let valueFontSmall = NSFont.systemFont(ofSize: 12, weight: .regular)
    private static let valueFontLarge = NSFont.systemFont(ofSize: 14, weight: .regular)
    
    private static func makeParagraphStyle(_ alignment: NSTextAlignment) -> NSParagraphStyle {
        let style = NSMutableParagraphStyle()
        style.alignment = alignment
        return style
    }
    private static let leftStyle = makeParagraphStyle(.left)
    private static let centerStyle = makeParagraphStyle(.center)
    private static let rightStyle = makeParagraphStyle(.right)
    
    private static func paragraphStyle(for alignment: String) -> NSParagraphStyle {
        switch alignment {
        case "center": return self.centerStyle
        case "right": return self.rightStyle
        default: return self.leftStyle
        }
    }
    
    private static func renderedPercent(_ value: Double) -> Int {
        guard value.isFinite else { return 0 }
        return Int(value.rounded(toPlaces: 2) * 100)
    }
    
    private static func utilizationBucket(_ value: Double, zones: colorZones) -> Int {
        if value >= 0 && value <= zones.orange {
            return 0
        } else if value >= zones.orange && value <= zones.red {
            return 1
        }
        return 2
    }
    
    private var labelState: Bool = true
    private var colorState: SColor = .monochrome
    private var alignmentState: String = "left"
    
    private var colors: [SColor] = SColor.allCases
    
    private var _value: Double = 0
    private var _pressureLevel: RAMPressure = .normal
    private var _colorZones: colorZones = (0.6, 0.8)
    private var _suffix: String = "%"
    private var hasDrawn: Bool = false
    
    private var defaultLabel: String
    private var _label: String
    
    private var width: CGFloat {
        (self.labelState ? 31 : 36) + (2*Constants.Widget.margin.x)
    }
    
    public init(title: String, config: NSDictionary?, preview: Bool = false) {
        var widgetTitle: String = title
        if config != nil {
            var configuration = config!
            
            if preview {
                if let previewConfig = config!["Preview"] as? NSDictionary {
                    configuration = previewConfig
                    if let value = configuration["Value"] as? String {
                        self._value = Double(value) ?? 0
                    }
                }
            }
            
            if let titleFromConfig = configuration["Title"] as? String {
                widgetTitle = titleFromConfig
            }
            if let label = configuration["Label"] as? Bool {
                self.labelState = label
            }
            if let unsupportedColors = configuration["Unsupported colors"] as? [String] {
                self.colors = self.colors.filter{ !unsupportedColors.contains($0.key) }
            }
            if let color = configuration["Color"] as? String {
                if let defaultColor = self.colors.first(where: { $0.key == color }) {
                    self.colorState = defaultColor
                }
            }
        }
        
        self.defaultLabel = widgetTitle
        self._label = widgetTitle
        super.init(.mini, title: widgetTitle, frame: CGRect(
            x: 0,
            y: Constants.Widget.margin.y,
            width: Constants.Widget.width + (2*Constants.Widget.margin.x),
            height: Constants.Widget.height - (2*Constants.Widget.margin.y)
        ))
        
        self.canDrawConcurrently = true
        
        if !preview {
            self.colorState = SColor.fromString(Store.shared.string(key: "\(self.title)_\(self.type.rawValue)_color", defaultValue: self.colorState.key))
            self.labelState = Store.shared.bool(key: "\(self.title)_\(self.type.rawValue)_label", defaultValue: self.labelState)
            self.alignmentState = Store.shared.string(key: "\(self.title)_\(self.type.rawValue)_alignment", defaultValue: self.alignmentState)
        }
    }
    
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
    
    public override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        
        var value: Double = 0
        var pressureLevel: RAMPressure = .normal
        var colorZones: colorZones = (0.6, 0.8)
        var label: String = ""
        var suffix: String = ""
        var colorState: SColor = .monochrome
        self.queue.sync {
            value = self._value
            pressureLevel = self._pressureLevel
            colorZones = self._colorZones
            label = self._label
            suffix = self._suffix
            colorState = self.colorState
            self.hasDrawn = true
        }
        
        let valueSize: CGFloat = self.labelState ? 12 : 14
        var origin: CGPoint = CGPoint(x: Constants.Widget.margin.x, y: (Constants.Widget.height-valueSize)/2)
        let alignedFlush: CGFloat = {
            switch self.alignmentState {
            case "center": return 0.5
            case "right": return 1.0
            default: return 0.0
            }
        }()
        let valueFlush: CGFloat = self.labelState ? alignedFlush : 0.5
        let textWidth = Double(self.width - (Constants.Widget.margin.x*2))
        
        var color: NSColor = .controlAccentColor
        switch colorState {
        case .systemAccent: color = .controlAccentColor
        case .utilization: color = value.usageColor(zones: colorZones, reversed: self.title == "BAT")
        case .pressure: color = pressureLevel.pressureColor()
        case .monochrome: color = (self.isDarkMode ? NSColor.white : NSColor.black)
        default: color = colorState.additional as? NSColor ?? .controlAccentColor
        }
        
        if let ctx = NSGraphicsContext.current?.cgContext {
            ctx.saveGState()
            ctx.textMatrix = .identity
            if self.labelState {
                let labelColor = self.isDarkMode ? NSColor.white : NSColor.textColor
                let labelLine = CTLineCreateWithAttributedString(NSAttributedString(string: label, attributes: [
                    .font: Self.labelFont,
                    .foregroundColor: labelColor
                ]))
                ctx.textPosition = CGPoint(x: origin.x + CGFloat(CTLineGetPenOffsetForFlush(labelLine, alignedFlush, textWidth)), y: 12)
                CTLineDraw(labelLine, ctx)
                origin.y = 1
            }
            let valueLine = CTLineCreateWithAttributedString(NSAttributedString(string: "\(Self.renderedPercent(value))\(suffix)", attributes: [
                .font: self.labelState ? Self.valueFontSmall : Self.valueFontLarge,
                .foregroundColor: color
            ]))
            ctx.textPosition = CGPoint(x: origin.x + CGFloat(CTLineGetPenOffsetForFlush(valueLine, valueFlush, textWidth)), y: origin.y)
            CTLineDraw(valueLine, ctx)
            ctx.restoreGState()
        } else {
            let alignedStyle = Self.paragraphStyle(for: self.alignmentState)
            let valueStyle = self.labelState ? alignedStyle : Self.centerStyle
            if self.labelState {
                let rect = CGRect(x: origin.x, y: 12, width: self.width - (Constants.Widget.margin.x*2), height: 7)
                NSAttributedString(string: label, attributes: [
                    .font: Self.labelFont,
                    .foregroundColor: self.isDarkMode ? NSColor.white : NSColor.textColor,
                    .paragraphStyle: alignedStyle
                ]).draw(with: rect)
                origin.y = 1
            }
            let rect = CGRect(x: origin.x, y: origin.y, width: self.width - (Constants.Widget.margin.x*2), height: valueSize+1)
            NSAttributedString(string: "\(Self.renderedPercent(value))\(suffix)", attributes: [
                .font: self.labelState ? Self.valueFontSmall : Self.valueFontLarge,
                .foregroundColor: color,
                .paragraphStyle: valueStyle
            ]).draw(with: rect)
        }
        
        self.setWidth(self.width)
    }
    
    public func setValue(_ newValue: Double) {
        let updated = self.queue.sync { () -> Bool in
            let oldPercent = Self.renderedPercent(self._value)
            let newPercent = Self.renderedPercent(newValue)
            let colorChanged = self.colorState == .utilization &&
                Self.utilizationBucket(self._value, zones: self._colorZones) != Self.utilizationBucket(newValue, zones: self._colorZones)
            self._value = newValue
            return !self.hasDrawn || oldPercent != newPercent || colorChanged
        }
        guard updated else { return }
        DispatchQueue.main.async(execute: {
            self.needsDisplay = true
        })
    }
    
    public func setPressure(_ newPressureLevel: RAMPressure) {
        let updated = self.queue.sync { () -> Bool in
            guard self._pressureLevel != newPressureLevel else { return false }
            self._pressureLevel = newPressureLevel
            return self.colorState == .pressure || !self.hasDrawn
        }
        guard updated else { return }
        DispatchQueue.main.async(execute: {
            self.needsDisplay = true
        })
    }
    
    public func setTitle(_ newTitle: String?) {
        var title = self.defaultLabel
        if let new = newTitle {
            title = new
        }
        let updated = self.queue.sync { () -> Bool in
            guard self._label != title else { return false }
            self._label = title
            return true
        }
        guard updated else { return }
        DispatchQueue.main.async(execute: {
            self.needsDisplay = true
        })
    }
    
    public func setColorZones(_ newColorZones: colorZones) {
        let updated = self.queue.sync { () -> Bool in
            guard self._colorZones != newColorZones else { return false }
            let oldBucket = Self.utilizationBucket(self._value, zones: self._colorZones)
            let newBucket = Self.utilizationBucket(self._value, zones: newColorZones)
            self._colorZones = newColorZones
            return (self.colorState == .utilization && oldBucket != newBucket) || !self.hasDrawn
        }
        guard updated else { return }
        DispatchQueue.main.async(execute: {
            self.needsDisplay = true
        })
    }
    
    public func setSuffix(_ newSuffix: String) {
        let updated = self.queue.sync { () -> Bool in
            guard self._suffix != newSuffix else { return false }
            self._suffix = newSuffix
            return true
        }
        guard updated else { return }
        DispatchQueue.main.async(execute: {
            self.needsDisplay = true
        })
    }
    
    // MARK: - Settings
    
    public override func settings() -> NSView {
        let view = SettingsContainerView()
        
        view.addArrangedSubview(PreferencesSection([
            PreferencesRow(localizedString("Label"), component: self.switchView(
                action: #selector(self.toggleLabel),
                state: self.labelState
            )),
            PreferencesRow(localizedString("Color"), component: self.colorSelectView(
                action: #selector(self.toggleColor),
                items: self.colors,
                selected: self.colorState.key
            )),
            PreferencesRow(localizedString("Alignment"), component: self.selectView(
                action: #selector(self.toggleAlignment),
                items: Alignments,
                selected: self.alignmentState
            ))
        ]))
        
        return view
    }
    
    @objc private func toggleColor(_ sender: NSMenuItem) {
        guard let key = sender.representedObject as? String else { return }
        let color = SColor.fromString(key, defaultValue: self.colorState)
        self.queue.sync {
            self.colorState = color
        }
        Store.shared.set(key: "\(self.title)_\(self.type.rawValue)_color", value: color.key)
        self.display()
    }
    
    @objc private func toggleLabel(_ sender: NSControl) {
        self.labelState = controlState(sender)
        Store.shared.set(key: "\(self.title)_\(self.type.rawValue)_label", value: self.labelState)
        self.display()
    }
    
    @objc private func toggleAlignment(_ sender: NSMenuItem) {
        guard let key = sender.representedObject as? String else { return }
        if let newAlignment = Alignments.first(where: { $0.key == key }) {
            self.alignmentState = newAlignment.key
        }
        Store.shared.set(key: "\(self.title)_\(self.type.rawValue)_alignment", value: key)
        self.display()
    }
}
