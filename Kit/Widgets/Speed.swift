//
//  Speed.swift
//  Kit
//
//  Created by Serhiy Mytrovtsiy on 24/05/2020.
//  Using Swift 5.0.
//  Running on macOS 10.15.
//
//  Copyright © 2020 Serhiy Mytrovtsiy. All rights reserved.
//

import Cocoa
import CoreText

public class SpeedWidget: WidgetWrapper {
    private static let oneRowValueFont = NSFont.systemFont(ofSize: 11, weight: .regular)
    private static let oneRowCharFont = NSFont.systemFont(ofSize: 12, weight: .regular)
    private static let twoRowsValueFont = NSFont.systemFont(ofSize: 9, weight: .light)
    private static let twoRowsCharFont = NSFont.systemFont(ofSize: 9, weight: .regular)
    
    private static func makeParagraphStyle(_ alignment: NSTextAlignment) -> NSParagraphStyle {
        let style = NSMutableParagraphStyle()
        style.alignment = alignment
        return style
    }
    private static let leftStyle = makeParagraphStyle(.left)
    private static let centerStyle = makeParagraphStyle(.center)
    private static let rightStyle = makeParagraphStyle(.right)
    private static let defaultStyle = NSParagraphStyle()
    
    private static func paragraphStyle(for alignment: String) -> NSParagraphStyle {
        switch alignment {
        case "center": return self.centerStyle
        case "right": return self.rightStyle
        default: return self.leftStyle
        }
    }
    
    private struct DisplaySignature: Equatable {
        let inputText: String
        let outputText: String
        let inputActive: Bool
        let outputActive: Bool
        let base: DataSizeBase
        let speedUnit: String
    }
    
    private var icon: String = "dots"
    private var valueState: Bool = true
    private var unitsState: Bool = true
    private var monochromeState: Bool = false
    private var valueColorState: String = "none"
    private var iconColorState: String = "default"
    private var valueAlignmentState: String = "right"
    private var modeState: String = "twoRows"
    private var iconAlignmentState: String = "left"
    private var displayValueState: String = "oi"
    
    private var inputColorState: SColor = .secondBlue
    private var outputColorState: SColor = .secondRed
    
    private var symbols: (input: String, output: String) = ("I", "O")
    private var words: (input: String, output: String) = ("Input", "Output")
    
    private var _inputValue: Int64 = 0
    private var _outputValue: Int64 = 0
    private var lastSignature: DisplaySignature? = nil
    
    private var width: CGFloat = 58
    
    private var valueColorView: NSPopUpButton? = nil
    private var valueAlignmentView: NSPopUpButton? = nil
    private var iconAlignmentView: NSPopUpButton? = nil
    private var iconColorView: NSPopUpButton? = nil
    private var displayModeView: NSPopUpButton? = nil
    
    private func inputColor(_ state: String, value: Int64) -> NSColor {
        if state == "none" { return .textColor }
        var color = self.monochromeState ? MonochromeColor.blue : (self.inputColorState.additional as? NSColor ?? NSColor.systemBlue)
        if value < 1024 {
            if state == "transparent" {
                color = .clear
            } else if state == "default" {
                color = .textColor
            }
        }
        return color
    }
    private func outputColor(_ state: String, value: Int64) -> NSColor {
        if state == "none" { return .textColor }
        var color = self.monochromeState ? MonochromeColor.red : (self.outputColorState.additional as? NSColor ?? NSColor.red)
        if value < 1024 {
            if state == "transparent" {
                color = .clear
            } else if state == "default" {
                color = .textColor
            }
        }
        return color
    }
    
    private var base: DataSizeBase {
        DataSizeBase(rawValue: Store.shared.string(key: "\(self.title)_base", defaultValue: "byte")) ?? .byte
    }
    private var speedUnit: String {
        let raw = Store.shared.string(key: "\(self.title)_speedUnit", defaultValue: NetworkSpeedUnitAuto)
        return raw == NetworkSpeedUnitAuto ? NetworkSpeedUnitAuto : networkSpeedUnit(from: raw).key
    }
    
    public init(title: String, config: NSDictionary?, preview: Bool = false) {
        let widgetTitle: String = title
        if config != nil {
            if let symbols = config!["Symbols"] as? NSDictionary {
                if let i = symbols["Input"] as? String { self.symbols.input = i }
                if let o = symbols["Output"] as? String { self.symbols.output = o }
            }
            if let icon = config!["Icon"] as? String { self.icon = icon }
            if let words = config!["Words"] as? NSDictionary {
                if let i = words["Input"] as? String { self.words.input = i }
                if let o = words["Output"] as? String { self.words.output = o }
            }
        }
        
        super.init(.speed, title: widgetTitle, frame: CGRect(
            x: 0,
            y: Constants.Widget.margin.y,
            width: self.width,
            height: Constants.Widget.height - (2*Constants.Widget.margin.y)
        ))
        self.canDrawConcurrently = true
        
        if !preview {
            self.valueState = Store.shared.bool(key: "\(self.title)_\(self.type.rawValue)_value", defaultValue: self.valueState)
            self.icon = Store.shared.string(key: "\(self.title)_\(self.type.rawValue)_icon", defaultValue: self.icon)
            self.unitsState = Store.shared.bool(key: "\(self.title)_\(self.type.rawValue)_units", defaultValue: self.unitsState)
            self.monochromeState = Store.shared.bool(key: "\(self.title)_\(self.type.rawValue)_monochrome", defaultValue: self.monochromeState)
            self.valueColorState = Store.shared.string(key: "\(self.title)_\(self.type.rawValue)_valueColor", defaultValue: self.valueColorState)
            if self.valueColorState == "0" {
                self.valueColorState = "none"
            }
            self.inputColorState = SColor.fromString(Store.shared.string(key: "\(self.title)_\(self.type.rawValue)_downloadColor", defaultValue: self.inputColorState.key))
            self.outputColorState = SColor.fromString(Store.shared.string(key: "\(self.title)_\(self.type.rawValue)_uploadColor", defaultValue: self.outputColorState.key))
            self.valueAlignmentState = Store.shared.string(key: "\(self.title)_\(self.type.rawValue)_valueAlignment", defaultValue: self.valueAlignmentState)
            self.modeState = Store.shared.string(key: "\(self.title)_\(self.type.rawValue)_mode", defaultValue: self.modeState)
            self.iconAlignmentState = Store.shared.string(key: "\(self.title)_\(self.type.rawValue)_iconAlignment", defaultValue: self.iconAlignmentState)
            self.iconColorState = Store.shared.string(key: "\(self.title)_\(self.type.rawValue)_iconColor", defaultValue: self.iconColorState)
            self.displayValueState = Store.shared.string(key: "\(self.title)_\(self.type.rawValue)_displayValue", defaultValue: self.displayValueState)
        }
        
        if preview {
            self._inputValue = 8947141
            self._outputValue = 478678
        }
    }
    
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
    
    public override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        
        let (inputVal, outputVal) = self.queue.sync { (self._inputValue, self._outputValue) }
        let base = self.base
        let speedUnit = self.speedUnit
        
        var width: CGFloat = 0
        switch self.modeState {
        case "oneRow":
            width = self.drawOneRow(input: inputVal, output: outputVal, base: base, speedUnit: speedUnit)
        case "twoRows":
            width = self.drawTwoRows(input: inputVal, output: outputVal, base: base, speedUnit: speedUnit)
        default:
            width = 0
        }
        
        self.setWidth(width)
    }
    
    // MARK: - one row
    
    private func drawOneRow(input: Int64, output: Int64, base: DataSizeBase, speedUnit: String) -> CGFloat {
        var width: CGFloat = Constants.Widget.margin.x
        
        if self.displayValueState.first == "i" {
            width = self.drawRowItem(
                initWidth: width,
                symbol: self.symbols.input,
                iconColor: self.inputColor(self.iconColorState, value: input),
                value: input,
                valueColor: self.inputColor(self.valueColorState, value: input),
                base: base,
                speedUnit: speedUnit
            )
        } else {
            width = self.drawRowItem(
                initWidth: width,
                symbol: self.symbols.output,
                iconColor: self.outputColor(self.iconColorState, value: output),
                value: output,
                valueColor: self.outputColor(self.valueColorState, value: output),
                base: base,
                speedUnit: speedUnit
            )
        }
        
        if self.displayValueState.count > 1 {
            width += Constants.Widget.spacing*3
            if self.displayValueState.last == "i" {
                width = self.drawRowItem(
                    initWidth: width,
                    symbol: self.symbols.input,
                    iconColor: self.inputColor(self.iconColorState, value: input),
                    value: input,
                    valueColor: self.inputColor(self.valueColorState, value: input),
                    base: base,
                    speedUnit: speedUnit
                )
            } else {
                width = self.drawRowItem(
                    initWidth: width,
                    symbol: self.symbols.output,
                    iconColor: self.outputColor(self.iconColorState, value: output),
                    value: output,
                    valueColor: self.outputColor(self.valueColorState, value: output),
                    base: base,
                    speedUnit: speedUnit
                )
            }
        }
        
        return width + Constants.Widget.margin.x
    }
    
    private func drawRowItem(initWidth: CGFloat, symbol: String, iconColor: NSColor, value: Int64, valueColor: NSColor, base: DataSizeBase, speedUnit: String) -> CGFloat {
        var width = initWidth
        
        if self.iconAlignmentState == "left" {
            switch self.icon {
            case "dots":
                width += self.drawDot(CGPoint(x: width, y: 0), color: iconColor)
            case "arrows":
                width += self.drawArrow(CGPoint(x: width, y: 0), symbol: symbol, color: iconColor)
            case "chars":
                width += self.drawChar(CGPoint(x: width, y: 0), symbol: symbol, color: iconColor)
            default: break
            }
            width += self.valueState && self.icon != "none" ? 2 : 0
        }
        
        if self.valueState {
            width += self.drawValue(value, offset: CGPoint(x: width, y: 0), color: valueColor, base: base, speedUnit: speedUnit)
        }
        
        if self.iconAlignmentState == "right" {
            if self.valueState {
                width += 2
            }
            switch self.icon {
            case "dots":
                width += self.drawDot(CGPoint(x: width, y: 0), color: iconColor)
            case "arrows":
                width += self.drawArrow(CGPoint(x: width, y: 0), symbol: symbol, color: iconColor)
            case "chars":
                width += self.drawChar(CGPoint(x: width, y: 0), symbol: symbol, color: iconColor)
            default: break
            }
        }
        
        return width
    }
    
    private func drawValue(_ value: Int64, offset: CGPoint, color: NSColor, base: DataSizeBase, speedUnit: String) -> CGFloat {
        var rowWidth: CGFloat = self.unitsState ? 58 : 32
        let height: CGFloat = self.frame.height
        let style = Self.paragraphStyle(for: self.valueAlignmentState)
        let size: CGFloat = 10
        
        let inputStringAttributes: [NSAttributedString.Key: Any] = [
            .font: Self.oneRowValueFont,
            .foregroundColor: color,
            .paragraphStyle: style
        ]
        
        let value = NSAttributedString(
            string: Units(bytes: value).getReadableSpeed(base: base, unit: speedUnit, omitUnits: !self.unitsState),
            attributes: inputStringAttributes
        )
        if speedUnit != NetworkSpeedUnitAuto {
            rowWidth = max(rowWidth, value.size().width.rounded(.up) + (Constants.Widget.margin.x*2))
        }
        let rect = CGRect(x: offset.x, y: (height-size)/2 + offset.y + 1, width: rowWidth - (Constants.Widget.margin.x*2), height: size)
        value.draw(with: rect)
        
        return rowWidth
    }
    
    private func drawDot(_ offset: CGPoint, color: NSColor) -> CGFloat {
        var size: CGFloat = 8
        var height: CGFloat = self.frame.height
        
        if self.modeState == "twoRows" {
            size = 6
            height /= 2
        }
        
        let circle = NSBezierPath(ovalIn: CGRect(x: offset.x, y: (height-size)/2 + offset.y, width: size, height: size))
        color.set()
        circle.fill()
        
        return size
    }
    
    private func drawArrow(_ offset: CGPoint, symbol: String, color: NSColor) -> CGFloat {
        let height = self.frame.height
        let size = height * 0.8
        let scaleFactor = NSScreen.main?.backingScaleFactor ?? 1
        let lineWidth: CGFloat = 1
        let arrowSize: CGFloat = 3 + (scaleFactor/2)
        let x = arrowSize + (lineWidth / 2)
        let y = (height - size)/2
        
        var start: CGPoint = CGPoint(x: offset.x + x, y: y)
        var end: CGPoint = CGPoint(x: offset.x + x, y: size + y)
        if symbol == "D" || symbol == "R" {
            start = CGPoint(x: offset.x + x, y: size + y)
            end = CGPoint(x: offset.x + x, y: y)
        } else if symbol == "U" || symbol == "W" {
            start = CGPoint(x: offset.x + x, y: y)
            end = CGPoint(x: offset.x + x, y: size + y)
        }
        
        let arrow = NSBezierPath()
        arrow.addArrow(
            start: start,
            end: end,
            pointerLineLength: arrowSize,
            arrowAngle: CGFloat(Double.pi / 5)
        )
        
        color.set()
        arrow.lineWidth = lineWidth
        arrow.stroke()
        arrow.close()
        
        return arrowSize
    }
    
    private func drawChar(_ offset: CGPoint, symbol: String, color: NSColor) -> CGFloat {
        let rowHeight: CGFloat = self.frame.height
        let height: CGFloat = 10
        let inputAttributes: [NSAttributedString.Key: Any] = [
            .font: Self.oneRowCharFont,
            .foregroundColor: color,
            .paragraphStyle: Self.defaultStyle
        ]
        let rect = CGRect(x: offset.x, y: offset.y + ((rowHeight-height)/2) + 1, width: 10, height: height)
        let str = NSAttributedString(string: symbol, attributes: inputAttributes)
        str.draw(with: rect)
        
        return 10
    }
    
    // MARK: - two rows
    
    private func drawTwoRows(input inputVal: Int64, output outputVal: Int64, base: DataSizeBase, speedUnit: String) -> CGFloat {
        var width: CGFloat = 7
        var x: CGFloat = 7
        
        if self.iconAlignmentState == "right" {
            x = 0
        }
        if self.icon == "none" {
            x = 0
            width = 0
        }
        
        if self.valueState {
            var rowWidth: CGFloat = self.unitsState ? 48 : 30
            let rowHeight: CGFloat = self.frame.height / 2
            let flush: CGFloat = {
                switch self.valueAlignmentState {
                case "center": return 0.5
                case "right": return 1.0
                default: return 0.0
                }
            }()
            
            let inputText = Units(bytes: inputVal).getReadableSpeed(base: base, unit: speedUnit, omitUnits: !self.unitsState)
            let outputText = Units(bytes: outputVal).getReadableSpeed(base: base, unit: speedUnit, omitUnits: !self.unitsState)
            let inputColor = self.inputColor(self.valueColorState, value: inputVal)
            let outputColor = self.outputColor(self.valueColorState, value: outputVal)
            
            let inputY: CGFloat = self.displayValueState == "io" ? rowHeight + 1 : 1
            let outputY: CGFloat = self.displayValueState == "io" ? 1 : rowHeight + 1
            
            if let ctx = NSGraphicsContext.current?.cgContext {
                let inputLine = CTLineCreateWithAttributedString(NSAttributedString(string: inputText, attributes: [
                    .font: Self.twoRowsValueFont,
                    .foregroundColor: inputColor
                ]))
                let outputLine = CTLineCreateWithAttributedString(NSAttributedString(string: outputText, attributes: [
                    .font: Self.twoRowsValueFont,
                    .foregroundColor: outputColor
                ]))
                if speedUnit != NetworkSpeedUnitAuto {
                    let maxW = max(CGFloat(CTLineGetTypographicBounds(inputLine, nil, nil, nil)),
                                   CGFloat(CTLineGetTypographicBounds(outputLine, nil, nil, nil)))
                    rowWidth = max(rowWidth, maxW.rounded(.up) + (Constants.Widget.margin.x*2))
                }
                let textWidth = Double(rowWidth - (Constants.Widget.margin.x*2))
                let textX = Constants.Widget.margin.x + x
                ctx.saveGState()
                ctx.textMatrix = .identity
                ctx.textPosition = CGPoint(x: textX + CGFloat(CTLineGetPenOffsetForFlush(inputLine, flush, textWidth)), y: inputY)
                CTLineDraw(inputLine, ctx)
                ctx.textPosition = CGPoint(x: textX + CGFloat(CTLineGetPenOffsetForFlush(outputLine, flush, textWidth)), y: outputY)
                CTLineDraw(outputLine, ctx)
                ctx.restoreGState()
            } else {
                let style = Self.paragraphStyle(for: self.valueAlignmentState)
                let input = NSAttributedString(string: inputText, attributes: [
                    .font: Self.twoRowsValueFont,
                    .foregroundColor: inputColor,
                    .paragraphStyle: style
                ])
                let output = NSAttributedString(string: outputText, attributes: [
                    .font: Self.twoRowsValueFont,
                    .foregroundColor: outputColor,
                    .paragraphStyle: style
                ])
                if speedUnit != NetworkSpeedUnitAuto {
                    rowWidth = max(rowWidth, max(input.size().width, output.size().width).rounded(.up) + (Constants.Widget.margin.x*2))
                }
                var rect = CGRect(x: Constants.Widget.margin.x + x, y: inputY, width: rowWidth - (Constants.Widget.margin.x*2), height: rowHeight)
                input.draw(with: rect)
                rect = CGRect(x: Constants.Widget.margin.x + x, y: outputY, width: rowWidth - (Constants.Widget.margin.x*2), height: rowHeight)
                output.draw(with: rect)
            }
            
            width += rowWidth
        }
        
        switch self.icon {
        case "dots":
            self.drawDots(width, input: inputVal, output: outputVal)
        case "arrows":
            self.drawArrows(width, input: inputVal, output: outputVal)
        case "chars":
            self.drawChars(width, input: inputVal, output: outputVal)
        default: break
        }
        
        return width
    }
    
    private func drawDots(_ width: CGFloat, input: Int64, output: Int64) {
        let rowHeight: CGFloat = self.frame.height / 2
        let size: CGFloat = 6
        let y: CGFloat = (rowHeight-size)/2
        let x: CGFloat = self.iconAlignmentState == "left" ? Constants.Widget.margin.x : Constants.Widget.margin.x+(width-6)
        let inputY: CGFloat = self.displayValueState == "io" ? 10.5 : y-0.2
        let outputdY: CGFloat = self.displayValueState == "io" ? y-0.2 : 10.5
        
        let inputCircle = NSBezierPath(ovalIn: CGRect(x: x, y: inputY, width: size, height: size))
        self.inputColor(self.iconColorState, value: input).set()
        inputCircle.fill()
        
        let outputCircle = NSBezierPath(ovalIn: CGRect(x: x, y: outputdY, width: size, height: size))
        self.outputColor(self.iconColorState, value: output).set()
        outputCircle.fill()
    }
    
    private func drawArrows(_ width: CGFloat, input: Int64, output: Int64) {
        let arrowAngle = CGFloat(Double.pi / 5)
        let half = self.frame.size.height / 2
        let scaleFactor = NSScreen.main?.backingScaleFactor ?? 1
        let lineWidth: CGFloat = 1
        let arrowSize: CGFloat = 3 + (scaleFactor/2)
        var x = Constants.Widget.margin.x + arrowSize + (lineWidth / 2)
        if self.iconAlignmentState == "right" {
            x += (width-7)
        }
        
        let inputYStart: CGFloat = self.displayValueState == "io" ? self.frame.size.height : half - Constants.Widget.spacing/2
        let inputYEnd: CGFloat = self.displayValueState == "io" ? (half + Constants.Widget.spacing/2)+1 : 1
        
        let outputYStart: CGFloat = self.displayValueState == "io" ? 0 : half + Constants.Widget.spacing/2
        let uploadYEnd: CGFloat = self.displayValueState == "io" ? (half - Constants.Widget.spacing/2)-1 : self.frame.size.height-1
        
        let inputArrow = NSBezierPath()
        inputArrow.addArrow(
            start: CGPoint(x: x, y: inputYStart),
            end: CGPoint(x: x, y: inputYEnd),
            pointerLineLength: arrowSize,
            arrowAngle: arrowAngle
        )
        
        self.inputColor(self.iconColorState, value: input).set()
        inputArrow.lineWidth = lineWidth
        inputArrow.stroke()
        inputArrow.close()
        
        let outputArrow = NSBezierPath()
        outputArrow.addArrow(
            start: CGPoint(x: x, y: outputYStart),
            end: CGPoint(x: x, y: uploadYEnd),
            pointerLineLength: arrowSize,
            arrowAngle: arrowAngle
        )
        
        self.outputColor(self.iconColorState, value: output).set()
        outputArrow.lineWidth = lineWidth
        outputArrow.stroke()
        outputArrow.close()
    }
    
    private func drawChars(_ width: CGFloat, input: Int64, output: Int64) {
        let rowHeight: CGFloat = self.frame.height / 2
        let inputY: CGFloat = self.displayValueState == "io" ? rowHeight+1 : 1
        let outputY: CGFloat = self.displayValueState == "io" ? 1 : rowHeight+1
        let x: CGFloat = self.iconAlignmentState == "left" ? Constants.Widget.margin.x : Constants.Widget.margin.x+(width-6)
        
        let inputAttributes: [NSAttributedString.Key: Any] = [
            .font: Self.twoRowsCharFont,
            .foregroundColor: self.inputColor(self.iconColorState, value: input),
            .paragraphStyle: Self.defaultStyle
        ]
        var rect = CGRect(x: x, y: inputY, width: 8, height: rowHeight)
        var str = NSAttributedString(string: self.symbols.input, attributes: inputAttributes)
        str.draw(with: rect)
        
        let outputAttributes: [NSAttributedString.Key: Any] = [
            .font: Self.twoRowsCharFont,
            .foregroundColor: self.outputColor(self.iconColorState, value: output),
            .paragraphStyle: Self.defaultStyle
        ]
        rect = CGRect(x: x, y: outputY, width: 8, height: rowHeight)
        str = NSAttributedString(string: self.symbols.output, attributes: outputAttributes)
        str.draw(with: rect)
    }
    
    // MARK: - settings
    
    public override func settings() -> NSView {
        let view = SettingsContainerView()
        
        let valueAlignment = self.selectView(
            action: #selector(self.toggleValueAlignment),
            items: Alignments,
            selected: self.valueAlignmentState
        )
        valueAlignment.isEnabled = self.valueState
        self.valueAlignmentView = valueAlignment
        
        let iconAlignment = self.selectView(
            action: #selector(self.toggleIconAlignment),
            items: Alignments.filter({ $0.key != "center" }),
            selected: self.iconAlignmentState
        )
        iconAlignment.isEnabled = self.icon != "none"
        self.iconAlignmentView = iconAlignment
        
        let iconColor = self.selectView(
            action: #selector(self.toggleIconColor),
            items: SpeedPictogramColor.filter({ $0.key != "none" }),
            selected: self.iconColorState
        )
        iconColor.isEnabled = self.icon != "none"
        self.iconColorView = iconColor
        
        let valueColor = self.selectView(
            action: #selector(self.toggleValueColor),
            items: SpeedPictogramColor,
            selected: self.valueColorState
        )
        valueColor.isEnabled = self.valueState
        self.valueColorView = valueColor
        
        let displayMode = self.selectView(
            action: #selector(self.changeDisplayMode),
            items: SensorsWidgetMode.filter({ $0.key == "oneRow" || $0.key == "twoRows"}),
            selected: self.modeState
        )
        displayMode.isEnabled = self.displayValueState.count > 1
        self.displayModeView = displayMode
        
        let sensorWidgetValue = SensorsWidgetValue.map { v in
            var value = v.value.replacingOccurrences(of: "input", with: localizedString(self.words.input), options: .literal, range: nil)
            value = value.replacingOccurrences(of: "output", with: localizedString(self.words.output), options: .literal, range: nil)
            return KeyValue_t(key: v.key, value: value)
        }
        
        view.addArrangedSubview(PreferencesSection([
            PreferencesRow(localizedString("Value"), component: self.selectView(
                action: #selector(self.changeDisplayValue),
                items: sensorWidgetValue,
                selected: self.displayValueState
            )),
            PreferencesRow(localizedString("Display mode"), component: displayMode)
        ]))
        
        view.addArrangedSubview(PreferencesSection([
            PreferencesRow(localizedString("Pictogram"), component: self.selectView(
                action: #selector(self.toggleIcon),
                items: SpeedPictogram,
                selected: self.icon
            )),
            PreferencesRow(localizedString("Colorize"), component: iconColor),
            PreferencesRow(localizedString("Alignment"), component: iconAlignment)
        ]))
        
        view.addArrangedSubview(PreferencesSection([
            PreferencesRow(localizedString("Value"), component: self.switchView(
                action: #selector(self.toggleValue),
                state: self.valueState
            )),
            PreferencesRow(localizedString("Colorize value"), component: valueColor),
            PreferencesRow(localizedString("Alignment"), component: valueAlignment),
            PreferencesRow(localizedString("Units"), component: self.switchView(
                action: #selector(self.toggleUnits),
                state: self.unitsState
            ))
        ]))
        
        view.addArrangedSubview(PreferencesSection([
            PreferencesRow(localizedString("Monochrome accent"), component: self.switchView(
                action: #selector(self.toggleMonochrome),
                state: self.monochromeState
            )),
            PreferencesRow(localizedString("Color of download"), component: self.colorSelectView(
                action: #selector(self.toggleInputColor),
                items: SColor.allColors,
                selected: self.inputColorState.key
            )),
            PreferencesRow(localizedString("Color of upload"), component: self.colorSelectView(
                action: #selector(self.toggleOutputColor),
                items: SColor.allColors,
                selected: self.outputColorState.key
            ))
        ]))
        
        return view
    }
    
    @objc private func changeDisplayValue(_ sender: NSMenuItem) {
        guard let key = sender.representedObject as? String else { return }
        var modeChanged = false
        self.queue.sync {
            self.displayValueState = key
            if key.count == 1 && self.modeState != "oneRow" {
                self.modeState = "oneRow"
                modeChanged = true
            }
            self.lastSignature = nil
        }
        
        if key.count == 1 {
            if modeChanged {
                Store.shared.set(key: "\(self.title)_\(self.type.rawValue)_mode", value: "oneRow")
            }
            self.displayModeView?.selectItem(at: 0)
        }
        self.displayModeView?.isEnabled = key.count > 1
        
        Store.shared.set(key: "\(self.title)_\(self.type.rawValue)_displayValue", value: key)
        self.display()
    }
    
    @objc private func changeDisplayMode(_ sender: NSMenuItem) {
        guard let key = sender.representedObject as? String else { return }
        self.queue.sync {
            self.modeState = key
            self.lastSignature = nil
        }
        Store.shared.set(key: "\(self.title)_\(self.type.rawValue)_mode", value: key)
        self.display()
    }
    
    @objc private func toggleValue(_ sender: NSControl) {
        let state = controlState(sender)
        self.queue.sync {
            self.valueState = state
            self.lastSignature = nil
        }
        
        self.valueColorView?.isEnabled = state
        self.valueAlignmentView?.isEnabled = state
        Store.shared.set(key: "\(self.title)_\(self.type.rawValue)_value", value: state)
        self.display()
    }
    
    @objc private func toggleUnits(_ sender: NSControl) {
        let state = controlState(sender)
        self.queue.sync {
            self.unitsState = state
            self.lastSignature = nil
        }
        Store.shared.set(key: "\(self.title)_\(self.type.rawValue)_units", value: state)
        self.display()
    }
    
    @objc private func toggleIcon(_ sender: NSMenuItem) {
        guard let key = sender.representedObject as? String else { return }
        self.queue.sync {
            self.icon = key
            self.lastSignature = nil
        }
        self.iconColorView?.isEnabled = key != "none"
        self.iconAlignmentView?.isEnabled = key != "none"
        Store.shared.set(key: "\(self.title)_\(self.type.rawValue)_icon", value: key)
        self.display()
    }
    
    @objc private func toggleMonochrome(_ sender: NSControl) {
        let state = controlState(sender)
        self.queue.sync {
            self.monochromeState = state
            self.lastSignature = nil
        }
        Store.shared.set(key: "\(self.title)_\(self.type.rawValue)_monochrome", value: state)
        self.display()
    }
    
    @objc private func toggleValueColor(_ sender: NSMenuItem) {
        guard let key = sender.representedObject as? String else { return }
        if let newColor = SpeedPictogramColor.first(where: { $0.key == key }) {
            self.queue.sync {
                self.valueColorState = newColor.key
                self.lastSignature = nil
            }
        }
        Store.shared.set(key: "\(self.title)_\(self.type.rawValue)_valueColor", value: key)
        self.display()
    }
    
    @objc private func toggleOutputColor(_ sender: NSMenuItem) {
        guard let key = sender.representedObject as? String else { return }
        let color = SColor.fromString(key, defaultValue: self.outputColorState)
        self.queue.sync {
            self.outputColorState = color
            self.lastSignature = nil
        }
        Store.shared.set(key: "\(self.title)_\(self.type.rawValue)_uploadColor", value: color.key)
        self.display()
    }
    @objc private func toggleInputColor(_ sender: NSMenuItem) {
        guard let key = sender.representedObject as? String else { return }
        let color = SColor.fromString(key, defaultValue: self.inputColorState)
        self.queue.sync {
            self.inputColorState = color
            self.lastSignature = nil
        }
        Store.shared.set(key: "\(self.title)_\(self.type.rawValue)_downloadColor", value: color.key)
        self.display()
    }
    
    public func setValue(input: Int64, output: Int64) {
        let input = abs(input)
        let output = abs(output)
        let base = self.base
        let speedUnit = self.speedUnit
        
        let updated = self.queue.sync { () -> Bool in
            self._inputValue = input
            self._outputValue = output
            
            let showInput = self.displayValueState.contains("i")
            let showOutput = self.displayValueState.contains("o")
            let omitUnits = !self.unitsState
            let inputText = (self.valueState && showInput) ? Units(bytes: input).getReadableSpeed(base: base, unit: speedUnit, omitUnits: omitUnits) : ""
            let outputText = (self.valueState && showOutput) ? Units(bytes: output).getReadableSpeed(base: base, unit: speedUnit, omitUnits: omitUnits) : ""
            let signature = DisplaySignature(
                inputText: inputText,
                outputText: outputText,
                inputActive: showInput && input >= 1024,
                outputActive: showOutput && output >= 1024,
                base: base,
                speedUnit: speedUnit
            )
            guard self.lastSignature != signature else { return false }
            self.lastSignature = signature
            return true
        }
        
        if updated {
            DispatchQueue.main.async(execute: {
                self.needsDisplay = true
            })
        }
    }
    
    @objc private func toggleValueAlignment(_ sender: NSMenuItem) {
        guard let key = sender.representedObject as? String else { return }
        if let newAlignment = Alignments.first(where: { $0.key == key }) {
            self.queue.sync {
                self.valueAlignmentState = newAlignment.key
                self.lastSignature = nil
            }
        }
        Store.shared.set(key: "\(self.title)_\(self.type.rawValue)_valueAlignment", value: key)
        self.display()
    }
    
    @objc private func toggleIconAlignment(_ sender: NSMenuItem) {
        guard let key = sender.representedObject as? String else { return }
        if let newAlignment = Alignments.first(where: { $0.key == key }) {
            self.queue.sync {
                self.iconAlignmentState = newAlignment.key
                self.lastSignature = nil
            }
        }
        Store.shared.set(key: "\(self.title)_\(self.type.rawValue)_iconAlignment", value: key)
        self.display()
    }
    
    @objc private func toggleIconColor(_ sender: NSMenuItem) {
        guard let key = sender.representedObject as? String else { return }
        if let newColor = SpeedPictogramColor.first(where: { $0.key == key }) {
            self.queue.sync {
                self.iconColorState = newColor.key
                self.lastSignature = nil
            }
        }
        Store.shared.set(key: "\(self.title)_\(self.type.rawValue)_iconColor", value: key)
        self.display()
    }
}
