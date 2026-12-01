//
//  Repeater.swift
//  Kit
//
//  Created by Serhiy Mytrovtsiy on 27/06/2022.
//  Using Swift 5.0.
//  Running on macOS 10.15.
//
//  Copyright © 2022 Serhiy Mytrovtsiy. All rights reserved.
//

import Foundation

private enum RepeaterState {
    case paused
    case running
}

internal class Repeater {
    private static let sharedTargetQueue = DispatchQueue(label: "eu.exelban.Stats.Repeater.pool", qos: .utility, attributes: .concurrent)
    
    private var callback: (() -> Void)
    private var state: RepeaterState = .paused
    
    private var timer: DispatchSourceTimer = DispatchSource.makeTimerSource(
        queue: DispatchQueue(label: "eu.exelban.Stats.Repeater", qos: .utility, target: Repeater.sharedTargetQueue)
    )
    
    internal init(seconds: Int, callback: @escaping (() -> Void)) {
        self.callback = callback
        self.setupTimer(seconds)
    }
    
    deinit {
        self.timer.setEventHandler {}
        self.timer.cancel()
        if self.state == .paused {
            self.timer.resume()
            self.state = .running
        }
    }
    
    private func setupTimer(_ interval: Int) {
        let step = max(1, interval)
        // Align to a shared wall-clock boundary so readers wake up together and
        // coalesce their menubar redraws into a single CoreAnimation commit.
        var tv = timeval()
        gettimeofday(&tv, nil)
        let nextSec = ((Int(tv.tv_sec) / step) + 1) * step
        let aligned = DispatchWallTime(timespec: timespec(tv_sec: nextSec, tv_nsec: 0))
        self.timer.schedule(
            wallDeadline: aligned,
            repeating: .seconds(step),
            leeway: .milliseconds(200)
        )
        self.timer.setEventHandler { [weak self] in
            self?.callback()
        }
    }
    
    internal func start() {
        guard self.state == .paused else { return }
        
        self.timer.resume()
        self.state = .running
    }
    
    internal func pause() {
        guard self.state == .running else { return }
        
        self.timer.suspend()
        self.state = .paused
    }
    
    internal func reset(seconds: Int, restart: Bool = false) {
        if self.state == .running {
            self.pause()
        }
        
        self.setupTimer(seconds)
        
        if restart {
            self.callback()
            self.start()
        }
    }
}
