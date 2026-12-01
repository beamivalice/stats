//
//  helpers.swift
//  Stats
//
//  Created by Serhiy Mytrovtsiy on 13/07/2020.
//  Using Swift 5.0.
//  Running on macOS 10.15.
//
//  Copyright © 2020 Serhiy Mytrovtsiy. All rights reserved.
//

import Cocoa
import Kit
import UserNotifications

extension AppDelegate {
    internal func parseArguments() {
        let args = CommandLine.arguments
        
        if args.contains("--reset") {
            debug("Receive --reset argument. Resetting store (UserDefaults)...")
            Store.shared.reset()
        }
        
        if args.contains("--perf-hooks") {
            self.installPerfHooks()
        }

        if let disableIndex = args.firstIndex(of: "--disable") {
            if args.indices.contains(disableIndex+1) {
                let disableModules = args[disableIndex+1].split(separator: ",")
                
                disableModules.forEach { (moduleName: Substring) in
                    if let module = modules.first(where: { $0.config.name.lowercased() == moduleName.lowercased()}) {
                        module.unmount()
                    }
                }
            }
        }
        
        if let mountIndex = args.firstIndex(of: "--mount-path") {
            if args.indices.contains(mountIndex+1) {
                let mountPath = args[mountIndex+1]
                let tmp = NSTemporaryDirectory()
                let stdTmp = (tmp as NSString).standardizingPath
                let stdMount = (mountPath as NSString).standardizingPath
                let inTmp = stdMount.hasPrefix(stdTmp) || stdMount.hasPrefix("/private/tmp/") || stdMount.hasPrefix("/tmp/")
                if inTmp, !stdMount.contains("..") {
                    let detach = Process()
                    detach.executableURL = URL(fileURLWithPath: "/usr/bin/hdiutil")
                    detach.arguments = ["detach", mountPath, "-force"]
                    try? detach.run()
                    detach.waitUntilExit()
                    try? FileManager.default.removeItem(atPath: mountPath)
                    
                    debug("DMG was unmounted and mountPath deleted")
                } else {
                    debug("rejected --mount-path outside tmp: \(mountPath)")
                }
            }
        }
        
        if let dmgIndex = args.firstIndex(of: "--dmg-path") {
            if args.indices.contains(dmgIndex+1) {
                let dmgPath = args[dmgIndex+1]
                let stdDmg = (dmgPath as NSString).standardizingPath
                let downloads = (try? FileManager.default.url(for: .downloadsDirectory, in: .userDomainMask, appropriateFor: nil, create: false).path) ?? ""
                let inDownloads = downloads.isEmpty || stdDmg.hasPrefix(downloads)
                if stdDmg.hasSuffix(".dmg"), !stdDmg.contains(".."), inDownloads {
                    try? FileManager.default.removeItem(atPath: dmgPath)
                    debug("DMG was deleted")
                } else {
                    debug("rejected --dmg-path: \(dmgPath)")
                }
            }
        }
    }
    
    internal func parseVersion() {
        let key = "version"
        let currentVersion = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as! String
        guard let updateInterval = AppUpdateInterval(rawValue: Store.shared.string(key: "update-interval", defaultValue: AppUpdateInterval.silent.rawValue)) else {
            return
        }
        
        if !Store.shared.exist(key: key) {
            debug("Previous version not detected. Current version (\(currentVersion) set")
        } else {
            let prevVersion = Store.shared.string(key: key, defaultValue: "")
            if prevVersion == currentVersion {
                return
            }
            
            if updateInterval != .silent && isNewestVersion(currentVersion: prevVersion, latestVersion: currentVersion) {
                let title: String = localizedString("Successfully updated")
                let subtitle: String = localizedString("Stats was updated to v", currentVersion)
                
                let id = showNotification(title: title, subtitle: subtitle, delegate: self)
                DispatchQueue.main.asyncAfter(deadline: .now() + 10) {
                    removeNotification(id)
                }
            }
            
            debug("Detected previous version \(prevVersion). Current version (\(currentVersion) set")
        }
        
        Store.shared.set(key: key, value: currentVersion)
    }
    
    internal func defaultValues() {
        if Store.shared.exist(key: "runAtLoginInitialized") {
            LaunchAtLogin.migrate()
        }
        
        self.updateDockIcon()
        
        self.checkIfShouldShowSupportWindow()
        self.supportActivity.interval = 60 * 60 * 24 * 30
        self.supportActivity.repeats = true
        self.supportActivity.schedule { (completion: @escaping NSBackgroundActivityScheduler.CompletionHandler) in
            DispatchQueue.main.async {
                self.checkIfShouldShowSupportWindow()
            }
            completion(NSBackgroundActivityScheduler.Result.finished)
        }
        
        self.supportRetryActivity.interval = 60 * 30
        self.supportRetryActivity.repeats = true
        self.supportRetryActivity.schedule { (completion: @escaping NSBackgroundActivityScheduler.CompletionHandler) in
            DispatchQueue.main.async {
                self.tryToShowSupportWindow()
            }
            completion(NSBackgroundActivityScheduler.Result.finished)
        }
        
        if let updateInterval = AppUpdateInterval(rawValue: Store.shared.string(key: "update-interval", defaultValue: AppUpdateInterval.silent.rawValue)) {
            self.updateActivity.invalidate()
            self.updateActivity.repeats = true
            
            debug("Application update interval is '\(updateInterval.rawValue)'")
            
            switch updateInterval {
            case .oncePerDay: self.updateActivity.interval = 60 * 60 * 24
            case .oncePerWeek: self.updateActivity.interval = 60 * 60 * 24 * 7
            case .oncePerMonth: self.updateActivity.interval = 60 * 60 * 24 * 30
            case .atStart:
                self.checkForNewVersion()
                return
            case .silent:
                self.checkForNewVersion(silent: true)
                return
            default: return
            }
            
            self.updateActivity.schedule { (completion: @escaping NSBackgroundActivityScheduler.CompletionHandler) in
                self.checkForNewVersion()
                completion(NSBackgroundActivityScheduler.Result.finished)
            }
        }
    }
    
    internal func setup(completion: @escaping () -> Void) {
        if Store.shared.exist(key: "setupProcess") || Store.shared.exist(key: "runAtLoginInitialized") {
            completion()
            return
        }
        
        debug("showing the setup window")
        
        let window = self.ensureSetupWindow()
        window.show()
        window.finishHandler = {
            debug("setup is finished, starting the app")
            completion()
        }
        Store.shared.set(key: "setupProcess", value: true)
    }
    
    internal func checkForNewVersion(silent: Bool = false) {
        updater.check { result, error in
            if error != nil {
                debug("error updater.check(): \(error!.localizedDescription)")
                return
            }
            
            guard let version: version_s = result else {
                debug("download error(): no version found")
                return
            }
            
            if !version.newest {
                return
            }
            
            if silent {
                if let url = URL(string: version.url) {
                    updater.download(url, completion: { path in
                        updater.install(path: path) { error in
                            if let error {
                                showAlert("Error update Stats", error, .critical)
                            }
                        }
                    })
                }
                return
            }
            
            debug("show update view because new version of app found: \(version.latest)")
            
            let center = UNUserNotificationCenter.current()
            center.getNotificationSettings { settings in
                DispatchQueue.main.async {
                    switch settings.authorizationStatus {
                    case .authorized, .provisional:
                        self.showUpdateNotification(version: version)
                    case .denied:
                        self.showUpdateWindow(version: version)
                    case .notDetermined:
                        center.requestAuthorization(options: [.sound, .alert, .badge], completionHandler: { (_, error) in
                            DispatchQueue.main.async {
                                if error == nil {
                                    NSApplication.shared.registerForRemoteNotifications()
                                    self.showUpdateNotification(version: version)
                                } else {
                                    self.showUpdateWindow(version: version)
                                }
                            }
                        })
                    @unknown default:
                        self.showUpdateWindow(version: version)
                        error_msg("unknown notification setting")
                    }
                }
            }
        }
    }
    
    public func checkIfShouldShowSupportWindow() {
        if !Store.shared.exist(key: "setupProcess") && !Store.shared.exist(key: "runAtLoginInitialized") {
            return
        }
        if SystemStats.shared.auth.hasCredentials() {
            guard let plan = SystemStats.shared.plan else { return }
            if plan != .free { return }
        }
        
        let now = Int(Date().timeIntervalSince1970)
        if !Store.shared.exist(key: "support_ts") {
            Store.shared.set(key: "support_ts", value: now)
            return
        }
        
        if Store.shared.bool(key: "support_pending", defaultValue: false) {
            self.tryToShowSupportWindow()
            return
        }
        
        let lastShow = Store.shared.int(key: "support_ts", defaultValue: now)
        let diff = (now - lastShow) / (60 * 60 * 24)
        if diff <= 31 {
            debug("The support window was shown \(diff) days ago, stopping...")
            return
        }
        
        self.markSupportPending()
    }
    
    internal func markSupportPending() {
        if !Store.shared.bool(key: "support_pending", defaultValue: false) {
            Store.shared.set(key: "support_pending", value: true)
            Store.shared.set(key: "support_pending_ts", value: Int(Date().timeIntervalSince1970))
        }
        self.tryToShowSupportWindow()
    }
    
    public func tryToShowSupportWindow(interaction: Bool = false) {
        guard Store.shared.bool(key: "support_pending", defaultValue: false) else { return }
        
        if SystemStats.shared.auth.hasCredentials() {
            guard let plan = SystemStats.shared.plan else { return }
            if plan != .free {
                Store.shared.set(key: "support_pending", value: false)
                return
            }
        }
        
        let now = Int(Date().timeIntervalSince1970)
        let pendingTS = Store.shared.int(key: "support_pending_ts", defaultValue: now)
        let pendingDays = (now - pendingTS) / (60 * 60 * 24)
        
        DispatchQueue.global(qos: .utility).async {
            if UserContext.isScreenLocked() {
                debug("the support window is delayed: the screen is locked")
                return
            }
            if !interaction && UserContext.secondsSinceLastInput() > 60 {
                debug("the support window is delayed: no recent user activity")
                return
            }
            if !(interaction && pendingDays > 7), let reason = UserContext.busyReason() {
                debug("the support window is delayed: \(reason)")
                return
            }
            DispatchQueue.main.async {
                guard Store.shared.bool(key: "support_pending", defaultValue: false) else { return }
                Store.shared.set(key: "support_pending", value: false)
                Store.shared.set(key: "support_ts", value: Int(Date().timeIntervalSince1970))
                self.ensureSupportWindow().show()
            }
        }
    }
    
    private func showUpdateNotification(version: version_s) {
        debug("show update notification")
        _ = showNotification(
            title: localizedString("New version available"),
            subtitle: localizedString("Click to install the new version of Stats"),
            userInfo: ["url": version.url],
            delegate: self
        )
    }
    
    private func showUpdateWindow(version: version_s) {
        debug("show update window")
        
        DispatchQueue.main.async(execute: {
            self.ensureUpdateWindow().open(version)
        })
    }
    
    @objc internal func listenForAppPause() {
        for m in modules {
            if self.pauseState && m.enabled {
                m.disable()
            } else if !self.pauseState && !m.enabled && Store.shared.bool(key: "\(m.config.name)_state", defaultValue: m.config.defaultState) {
                m.enable()
            }
        }
        self.icon()
        self.updateKeyboardMonitors()
    }
    
    internal func icon() {
        if self.pauseState {
            guard self.menuBarItem == nil else { return }
            
            self.menuBarItem = NSStatusBar.system.statusItem(withLength: AppIcon.size.width)
            DispatchQueue.main.async(execute: {
                self.menuBarItem?.autosaveName = "Stats"
            })
            self.menuBarItem?.button?.addSubview(AppIcon())
            
            self.menuBarItem?.button?.target = self
            self.menuBarItem?.button?.action = #selector(self.openSettings)
            self.menuBarItem?.button?.sendAction(on: [.leftMouseDown, .rightMouseDown])
        } else {
            if let item = self.menuBarItem {
                NSStatusBar.system.removeStatusItem(item)
            }
            self.menuBarItem = nil
        }
    }
    
    @objc internal func openSettings() {
        NotificationCenter.default.post(name: .toggleSettings, object: nil, userInfo: ["module": "Dashboard"])
    }
    
    // Opt-in (launch with --perf-hooks): lets a profiling script open or close a module popup with
    // `eu.exelban.Stats.perf.togglePopup` (object: "CPU" toggles, "CPU=1" opens, "CPU=0" closes), the same way
    // the keyboard shortcut does.
    private func installPerfHooks() {
        DistributedNotificationCenter.default().addObserver(
            forName: Notification.Name("eu.exelban.Stats.perf.togglePopup"), object: nil, queue: .main
        ) { notification in
            guard let object = notification.object as? String else { return }
            let parts = object.split(separator: "=", maxSplits: 1).map(String.init)
            let name = parts[0]
            guard let module = modules.first(where: { $0.enabled && $0.name.lowercased() == name.lowercased() }) else { return }
            if parts.count == 2, module.isPopupVisible == (parts[1] == "1") { return }
            guard let widget = module.menuBar.widgets.first(where: { $0.isActive }),
                  let window = widget.item.window else { return }
            NotificationCenter.default.post(name: .togglePopup, object: nil, userInfo: [
                "module": module.name,
                "widget": widget.type,
                "origin": window.frame.origin,
                "center": window.frame.width/2
            ])
        }
        // `eu.exelban.Stats.perf.dumpProcesses` (object: output path under /tmp) writes what the CPU/RAM popups
        // would list, so a script can compare it with `top`.
        DistributedNotificationCenter.default().addObserver(
            forName: Notification.Name("eu.exelban.Stats.perf.dumpProcesses"), object: nil, queue: nil
        ) { notification in
            guard let path = notification.object as? String,
                  (path as NSString).standardizingPath.hasPrefix("/private/tmp/") || path.hasPrefix("/tmp/") else { return }
            DispatchQueue.global(qos: .utility).async {
                let samples = ProcessSampler.shared.sample()
                let cpu = samples.sorted { $0.cpu > $1.cpu }.prefix(10).map { "cpu \($0.pid) \($0.command) \($0.cpu)" }
                let mem = samples.sorted { $0.memory > $1.memory }.prefix(10).map { "mem \($0.pid) \($0.command) \($0.memory / 1048576)M" }
                try? (cpu + mem).joined(separator: "\n").write(toFile: path, atomically: true, encoding: .utf8)
            }
        }
    }

    internal func updateKeyboardMonitors() {
        let hasShortcuts = modules.contains { $0.enabled && !$0.popupKeyboardShortcut.isEmpty }
        if hasShortcuts {
            if self.globalKeyMonitor == nil {
                self.globalKeyMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.keyDown, .flagsChanged]) { [weak self] event in
                    self?.handleKeyEvent(event)
                }
            }
            if self.localKeyMonitor == nil {
                self.localKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .flagsChanged]) { [weak self] event in
                    self?.handleKeyEvent(event)
                    return event
                }
            }
        } else {
            if let monitor = self.globalKeyMonitor {
                NSEvent.removeMonitor(monitor)
                self.globalKeyMonitor = nil
            }
            if let monitor = self.localKeyMonitor {
                NSEvent.removeMonitor(monitor)
                self.localKeyMonitor = nil
            }
        }
    }
    
    internal func handleKeyEvent(_ event: NSEvent) {
        var keyCodes: [UInt16] = []
        if event.modifierFlags.contains(.control) { keyCodes.append(59) }
        if event.modifierFlags.contains(.shift) { keyCodes.append(60) }
        if event.modifierFlags.contains(.command) { keyCodes.append(55) }
        if event.modifierFlags.contains(.option) { keyCodes.append(58) }
        keyCodes.append(event.keyCode)
        
        guard !keyCodes.isEmpty,
              let module = modules.first(where: { $0.enabled && $0.popupKeyboardShortcut == keyCodes }),
              let widget = module.menuBar.widgets.first(where: { $0.isActive }),
              let window = widget.item.window else { return }
        
        NotificationCenter.default.post(name: .togglePopup, object: nil, userInfo: [
            "module": module.name,
            "widget": widget.type,
            "origin": window.frame.origin,
            "center": window.frame.width/2
        ])
    }
    
    // Workaround for the WindowServer "Invalid window" log spam on macOS Tahoe (#3212, #2829).
    //
    // On Tahoe every layout pass on an NSStatusBarWindow schedules a tiling-constraints sync
    // (-[NSWindow(NSFullScreen) _refreshTilingConstraints:]) that calls
    // SLSPackagesSetWindowConstraints with the window number. A status bar window has no regular
    // server-side window on Tahoe (the low 32 bits of its windowNumber are zero), so WindowServer
    // rejects every call and logs "_CGXPackagesSetWindowConstraints: Invalid window" on each
    // widget update. The gate (-[NSWindow(NSFullScreen) _needsTilingConstraintUpdate]) returns
    // true whenever the app is inactive, which for a menu bar app is almost always.
    //
    // Overriding the gate on NSStatusBarWindow only (a status bar window can never be tiled)
    // stops the sync from ever being scheduled; all other windows keep the default behavior.
    internal func suppressStatusBarTilingConstraintUpdates() {
        guard #available(macOS 26.0, *) else { return }
        let selector = NSSelectorFromString("_needsTilingConstraintUpdate")
        guard let cls = NSClassFromString("NSStatusBarWindow"),
              let method = class_getInstanceMethod(cls, selector) else { return }
        let block: @convention(block) (AnyObject) -> Bool = { _ in false }
        class_addMethod(cls, selector, imp_implementationWithBlock(block), method_getTypeEncoding(method))
    }
}
