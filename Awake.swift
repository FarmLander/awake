// Чашка в строке меню. Левый клик переключает бодрствование, правый открывает настройки.
import AppKit
import IOKit.pwr_mgt
import IOKit.ps

final class App: NSObject, NSApplicationDelegate {
    let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    let defaults = UserDefaults.standard
    let lid = Lid()
    let closeSound = Bundle.main.url(forResource: "alert", withExtension: "wav")
        .flatMap { NSSound(contentsOf: $0, byReference: false) }
    var assertion: IOPMAssertionID = 0
    var batteryTimer: Timer?
    var activity: NSObjectProtocol?
    let agentPath = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/LaunchAgents/local.farmlander.awake.plist").path

    var active: Bool { assertion != 0 }
    var keepDisplay: Bool {
        get { defaults.bool(forKey: "keepDisplay") }
        set { defaults.set(newValue, forKey: "keepDisplay") }
    }
    var useSound: Bool {
        get { defaults.bool(forKey: "lidSound") }
        set { defaults.set(newValue, forKey: "lidSound") }
    }

    func applicationDidFinishLaunching(_ n: Notification) {
        defaults.register(defaults: ["lidSound": true])
        if let b = item.button {
            b.target = self
            b.action = #selector(clicked)
            b.sendAction(on: [.leftMouseUp, .rightMouseUp])
        }
        lid.onChange = { [weak self] closed in self?.changedLid(closed) }
        lid.onFailure = { [weak self] in
            self?.finishLid()
            self?.warning("Режим крышки прерван", "Откройте меню чашки и включите режим заново. Если это не помогает, перезагрузите Mac.")
        }
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(updatePower),
            name: NSWorkspace.didWakeNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(updatePower),
            name: ProcessInfo.thermalStateDidChangeNotification, object: nil)
        let timer = Timer(timeInterval: 15, repeats: true) { [weak self] _ in self?.updatePower() }
        RunLoop.main.add(timer, forMode: .common)
        batteryTimer = timer
        if defaults.bool(forKey: "active") { setActive(true) } else { redraw() }
        // Автозапуск восстанавливает только исходную функцию чашки.
        if CommandLine.arguments.contains("--lid-on") { enableLid() }
    }

    func applicationWillTerminate(_ n: Notification) {
        batteryTimer?.invalidate()
        finishLid()
        release()
    }

    @objc func clicked() {
        let e = NSApp.currentEvent
        if e?.type == .rightMouseUp || e?.modifierFlags.contains(.control) == true {
            showMenu()
        } else {
            setActive(!active)
        }
    }

    func warning(_ title: String, _ message: String) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        NSApp.activate(ignoringOtherApps: true)
        alert.runModal()
    }

    func setActive(_ on: Bool) {
        if on {
            if let reason = protectionReason(checkHeat: lid.enabled) {
                setActive(false)
                warning("«Не спать» выключено", reason)
                return
            }
            // Закрытый экран не нужно держать включённым даже при галочке «Не гасить экран».
            let type = (keepDisplay && !lid.closed ? kIOPMAssertionTypePreventUserIdleDisplaySleep : kIOPMAssertionTypePreventUserIdleSystemSleep) as CFString
            var id: IOPMAssertionID = 0
            guard IOPMAssertionCreateWithName(type, IOPMAssertionLevel(kIOPMAssertionLevelOn),
                    "Awake" as CFString, &id) == kIOReturnSuccess else {
                setActive(false)
                warning("Не удалось запретить сон", "Проверьте настройки питания Mac.")
                return
            }
            release()
            assertion = id
        } else {
            finishLid()
            release()
        }
        defaults.set(active, forKey: "active")
        redraw()
    }

    func release() {
        if assertion != 0 { IOPMAssertionRelease(assertion); assertion = 0 }
    }

    func enableLid() {
        if let reason = protectionReason(checkHeat: true) {
            warning("Режим крышки недоступен", reason)
            return
        }
        if !active { setActive(true) }
        guard active, !lid.enabled else { return }
        guard lid.start() else {
            warning("Режим крышки недоступен", "Mac не подтвердил переключение. При закрытии крышки он может уснуть.")
            return
        }
        activity = ProcessInfo.processInfo.beginActivity(options: .userInitiatedAllowingIdleSystemSleep,
                                                         reason: "Контроль крышки и батареи")
        redraw()
    }

    func finishLid() {
        let restored = lid.stop()
        if let a = activity { ProcessInfo.processInfo.endActivity(a); activity = nil }
        redraw()
        if !restored {
            warning("Не удалось вернуть сон по крышке", "Перезагрузите Mac, прежде чем убирать его в сумку.")
        }
    }

    func changedLid(_ closed: Bool) {
        guard active, lid.enabled else { return }
        if keepDisplay { setActive(true) }
        guard closed, lid.enabled else { return }
        if useSound {
            closeSound?.stop()
            closeSound?.play()
        }
        // Не тушим внешние мониторы. Повторно проверяем датчик на случай быстрого открытия.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) { [weak self] in
            guard let self = self, self.lid.enabled else { return }
            self.lid.readState()
            guard self.lid.closed, NSScreen.screens.count == 1, CGDisplayIsBuiltin(CGMainDisplayID()) != 0,
                  CGDisplayIsAsleep(CGMainDisplayID()) == 0 else { return }
            let task = Process()
            task.executableURL = URL(fileURLWithPath: "/usr/bin/pmset")
            task.arguments = ["displaysleepnow"]
            try? task.run()
        }
    }

    func redraw() {
        guard let b = item.button else { return }
        let name = active ? "cup.and.saucer.fill" : "cup.and.saucer"
        let state = lid.enabled ? "Mac работает и с закрытой крышкой"
            : active ? "Mac не засыпает от бездействия" : "Обычный сон"
        let img = NSImage(systemSymbolName: name, accessibilityDescription: state)
        img?.isTemplate = true
        b.image = img
        b.appearsDisabled = false
        b.toolTip = state + (active && keepDisplay ? ". Экран остаётся включённым при открытой крышке" : "")
            + (lid.enabled ? ". Перед переноской выключите режим" : "")
            + ".\nКлик — " + (active ? "выключить" : "включить") + ". Правый клик — настройки."
    }

    func showMenu() {
        let menu = NSMenu()
        func option(_ name: String, _ action: Selector, _ checked: Bool) -> NSMenuItem {
            let entry = NSMenuItem(title: name, action: action, keyEquivalent: "")
            entry.target = self
            entry.state = checked ? .on : .off
            menu.addItem(entry)
            return entry
        }
        let title = lid.enabled ? "Работает и с закрытой крышкой" : active ? "Не засыпает при открытой крышке" : "Обычный сон"
        menu.addItem(NSMenuItem(title: title, action: nil, keyEquivalent: ""))
        menu.addItem(.separator())
        _ = option("Не засыпать", #selector(toggleActive), active)
        _ = option("Не гасить экран", #selector(toggleDisplay), keepDisplay)
        menu.addItem(.separator())
        let mode = option("Работать с закрытой крышкой", #selector(toggleLid), lid.enabled)
        mode.toolTip = "До отключения чашки или выхода. Автоотключение при 10% заряда или сильном нагреве."
        let sound = option("Сигнал VAIO при закрытии", #selector(toggleSound), useSound)
        sound.toolTip = "Только в режиме закрытой крышки. Музыка продолжит играть и без сигнала."
        if lid.enabled {
            menu.addItem(NSMenuItem(title: "Перед переноской выключите режим", action: nil, keyEquivalent: ""))
        }
        menu.addItem(.separator())
        _ = option("Открывать при входе", #selector(toggleLogin), FileManager.default.fileExists(atPath: agentPath))
        menu.addItem(NSMenuItem(title: "Выйти", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
        item.menu = menu
        item.button?.performClick(nil)
        item.menu = nil
    }

    @objc func toggleActive() { setActive(!active) }
    @objc func toggleSound() { useSound.toggle() }
    @objc func toggleLid() {
        if lid.enabled { finishLid() } else { enableLid() }
    }
    @objc func toggleDisplay() {
        keepDisplay.toggle()
        if active { setActive(true) } else { redraw() }
    }

    @objc func toggleLogin() {
        if FileManager.default.fileExists(atPath: agentPath) {
            try? FileManager.default.removeItem(atPath: agentPath)
        } else {
            let plist: [String: Any] = [
                "Label": "local.farmlander.awake",
                "ProgramArguments": [Bundle.main.executablePath ?? ""],
                "RunAtLoad": true,
                "ProcessType": "Interactive",
            ]
            try? FileManager.default.createDirectory(atPath: (agentPath as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
            if let data = try? PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0) {
                FileManager.default.createFile(atPath: agentPath, contents: data)
            }
        }
    }

    func protectionReason(checkHeat: Bool) -> String? {
        if checkHeat {
            let heat = ProcessInfo.processInfo.thermalState
            if heat == .serious || heat == .critical {
                return "Mac сильно нагрелся. Дайте ему остыть на открытой поверхности."
            }
        }
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let list = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef] else { return nil }
        for ps in list {
            guard let d = IOPSGetPowerSourceDescription(info, ps)?.takeUnretainedValue() as? [String: Any],
                  let cap = d[kIOPSCurrentCapacityKey] as? Int, let max = d[kIOPSMaxCapacityKey] as? Int, max > 0,
                  (d[kIOPSPowerSourceStateKey] as? String) == kIOPSBatteryPowerValue else { continue }
            if cap * 100 / max <= 10 {
                return "Батарея почти села (\(cap * 100 / max)%). Подключите питание."
            }
        }
        return nil
    }

    @objc func updatePower() {
        guard active else { return }
        if let reason = protectionReason(checkHeat: lid.enabled) {
            setActive(false)
            warning("«Не спать» выключено", reason)
            return
        }
        lid.refresh()
    }
}
