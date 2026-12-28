import AppKit
import IOKit.pwr_mgt

// Только текущая сессия. Не меняем настройки pmset и не мешаем ручному сну.
// Состояние крышки общее с powerd. Отдельный процесс отпускает его даже при
// аварии интерфейса, когда закрывается канал с родителем.
final class Lid {
    private var guardProcess: Process?
    private var channel: FileHandle?
    private var root: io_service_t = 0
    private var port: IONotificationPortRef?
    private var registration: io_object_t = 0
    private(set) var closed = false
    var enabled: Bool { guardProcess != nil }
    var onChange: ((Bool) -> Void)?
    var onFailure: (() -> Void)?

    private static func setClosedMode(_ enabled: Bool) -> Bool {
        let connection = IOPMFindPowerManagement(mach_port_t(MACH_PORT_NULL))
        guard connection != IO_OBJECT_NULL else { return false }
        defer { IOServiceClose(connection) }
        var flag: UInt64 = enabled ? 1 : 0
        return IOConnectCallScalarMethod(connection, UInt32(kPMSetClamshellSleepState),
                                         &flag, 1, nil, nil) == KERN_SUCCESS
    }

    private static func waitForInput(_ fd: Int32, milliseconds: Int32) -> Bool {
        var poller = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
        var count: Int32
        repeat { count = poll(&poller, 1, milliseconds) } while count < 0 && errno == EINTR
        guard count == 1 else { return false }
        var value: UInt8 = 0
        return read(fd, &value, 1) == 1 && value == 1
    }

    private static func send(_ fd: Int32) -> Bool {
        var value: UInt8 = 1
        return write(fd, &value, 1) == 1
    }

    // Вспомогательный процесс запускается тем же пользователем, без sudo.
    // Контрольный байт приходит каждые 15 с и после пробуждения.
    static func runGuard() -> Int32 {
        guard CommandLine.arguments.count == 3,
              let owner = Int32(CommandLine.arguments[2]), owner > 1, getppid() == owner,
              isatty(STDIN_FILENO) == 0 else { return 2 }
        signal(SIGPIPE, SIG_IGN)
        guard setClosedMode(true) else { return 3 }
        if send(STDOUT_FILENO) {
            while waitForInput(STDIN_FILENO, milliseconds: 120_000) {
                guard getppid() == owner, setClosedMode(true) else { break }
            }
        }
        return setClosedMode(false) ? 0 : 4
    }

    private func isClosed() -> Bool? {
        guard root != 0 else { return nil }
        return IORegistryEntryCreateCFProperty(root, kAppleClamshellStateKey as CFString,
                                               kCFAllocatorDefault, 0)?.takeRetainedValue() as? Bool
    }

    private func observe() -> Bool {
        root = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPMrootDomain"))
        guard let initial = isClosed(), let receiver = IONotificationPortCreate(kIOMainPortDefault) else {
            return false
        }
        closed = initial
        port = receiver
        IONotificationPortSetDispatchQueue(receiver, .main)
        // В Swift макрос kIOPMMessageClamshellStateChange недоступен.
        // Проверяем датчик при уведомлении и озвучиваем только переход в закрытое состояние.
        return IOServiceAddInterestNotification(receiver, root, kIOGeneralInterest, { context, _, _, _ in
            guard let ctx = context else { return }
            Unmanaged<Lid>.fromOpaque(ctx).takeUnretainedValue().readState()
        }, Unmanaged.passUnretained(self).toOpaque(), &registration) == KERN_SUCCESS
    }

    private func unobserve() {
        if registration != 0 { IOObjectRelease(registration); registration = 0 }
        if let receiver = port { IONotificationPortDestroy(receiver); port = nil }
        if root != 0 { IOObjectRelease(root); root = 0 }
        closed = false
    }

    func readState() {
        guard enabled, let now = isClosed(), now != closed else { return }
        closed = now
        onChange?(now)
    }

    func start() -> Bool {
        if enabled { return true }
        guard let executable = Bundle.main.executableURL, observe() else {
            unobserve()
            return false
        }
        let worker = Process()
        let control = Pipe()
        let ready = Pipe()
        worker.executableURL = executable
        worker.arguments = ["--lid-guard", String(getpid())]
        worker.standardInput = control
        worker.standardOutput = ready
        let writer = control.fileHandleForWriting
        _ = fcntl(writer.fileDescriptor, F_SETNOSIGPIPE, 1)
        worker.terminationHandler = { [weak self] process in
            DispatchQueue.main.async {
                guard let self = self, self.guardProcess === process else { return }
                self.stop()
                self.onFailure?()
            }
        }
        do { try worker.run() } catch { unobserve(); return false }
        guardProcess = worker
        channel = writer
        guard Self.waitForInput(ready.fileHandleForReading.fileDescriptor, milliseconds: 2500) else {
            stop()
            return false
        }
        readState()
        return true
    }

    func refresh() {
        guard let channel = channel else { return }
        if !Self.send(channel.fileDescriptor) {
            stop()
            onFailure?()
        } else {
            readState()
        }
    }

    @discardableResult func stop() -> Bool {
        guard let worker = guardProcess else { return true }
        guardProcess = nil
        unobserve()
        channel?.closeFile()
        channel = nil
        // Не допускаем, чтобы старый процесс снял флаг после нового включения.
        worker.waitUntilExit()
        if worker.terminationReason == .exit && [0, 2, 3].contains(worker.terminationStatus) { return true }
        return Self.setClosedMode(false)
    }
}
