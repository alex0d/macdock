import CoreFoundation
import Darwin
import Dispatch
import Foundation
import Virtualization

public final class VirtualMachineRunner {
    public init() {}

    public func run(kernel: URL, initrd: URL, disk: URL, cpuCount: Int, memoryMiB: Int) throws {
        guard Thread.isMainThread else {
            throw RunnerError.mainThreadRequired
        }
        guard cpuCount > 0, memoryMiB > 0 else {
            throw RunnerError.invalidResources
        }
        let (memorySize, overflow) = UInt64(memoryMiB).multipliedReportingOverflow(by: 1_048_576)
        guard !overflow else {
            throw RunnerError.invalidResources
        }

        let bootLoader = VZLinuxBootLoader(kernelURL: kernel)
        bootLoader.initialRamdiskURL = initrd
        bootLoader.commandLine = "console=hvc0 quiet panic=-1"

        let console = VZVirtioConsoleDeviceSerialPortConfiguration()
        console.attachment = VZFileHandleSerialPortAttachment(
            fileHandleForReading: .standardInput,
            fileHandleForWriting: .standardOutput
        )

        let diskAttachment = try VZDiskImageStorageDeviceAttachment(url: disk, readOnly: false)
        let configuration = VZVirtualMachineConfiguration()
        configuration.bootLoader = bootLoader
        configuration.cpuCount = cpuCount
        configuration.memorySize = memorySize
        configuration.serialPorts = [console]
        configuration.storageDevices = [VZVirtioBlockDeviceConfiguration(attachment: diskAttachment)]
        configuration.entropyDevices = [VZVirtioEntropyDeviceConfiguration()]
        try configuration.validate()

        let session = ConsoleSession(machine: VZVirtualMachine(configuration: configuration))
        try session.run()
    }
}

private final class ConsoleSession: NSObject, VZVirtualMachineDelegate {
    private let machine: VZVirtualMachine
    private var result: Result<Void, Error>?
    private var interruption: Int32?

    init(machine: VZVirtualMachine) {
        self.machine = machine
        super.init()
        machine.delegate = self
    }

    func run() throws {
        var signals: [(number: Int32, original: sigaction, source: DispatchSourceSignal)] = []
        defer {
            for (number, original, source) in signals {
                source.cancel()
                var original = original
                _ = sigaction(number, &original, nil)
            }
        }
        for number in [SIGHUP, SIGINT, SIGQUIT, SIGTERM] {
            var ignored = sigaction()
            ignored.__sigaction_u.__sa_handler = SIG_IGN
            sigemptyset(&ignored.sa_mask)
            var original = sigaction()
            guard sigaction(number, &ignored, &original) == 0 else {
                throw RunnerError.posix(operation: "sigaction", code: errno)
            }
            let source = DispatchSource.makeSignalSource(signal: number, queue: .main)
            source.setEventHandler { [weak self] in self?.interrupt(number) }
            signals.append((number, original, source))
            source.activate()
        }

        let terminal = try enterRawTerminal()
        defer {
            if var terminal {
                while tcsetattr(STDIN_FILENO, TCSANOW, &terminal) == -1 && errno == EINTR {}
            }
        }

        machine.start { result in
            switch result {
            case .success:
                self.stopIfInterrupted()
            case let .failure(error):
                self.finish(.failure(error))
            }
        }

        // Virtualization delivers callbacks on the main queue. Keep servicing it until shutdown.
        if result == nil {
            CFRunLoopRun()
        }
        guard let result else {
            throw RunnerError.runLoopStopped
        }
        try result.get()
    }

    func guestDidStop(_ virtualMachine: VZVirtualMachine) {
        finish(.success(()))
    }

    func virtualMachine(_ virtualMachine: VZVirtualMachine, didStopWithError error: Error) {
        finish(.failure(error))
    }

    private func interrupt(_ signal: Int32) {
        guard result == nil, interruption == nil else { return }
        interruption = signal
        stopIfInterrupted()
    }

    private func stopIfInterrupted() {
        guard result == nil, interruption != nil, machine.canStop else { return }
        machine.stop { error in
            if let error {
                self.finish(.failure(error))
            } else {
                self.finish(.success(()))
            }
        }
    }

    private func finish(_ result: Result<Void, Error>) {
        guard self.result == nil else { return }
        if case .success = result, let interruption {
            self.result = .failure(RunnerError.interrupted(interruption))
        } else {
            self.result = result
        }
        CFRunLoopStop(CFRunLoopGetMain())
    }

    private func enterRawTerminal() throws -> termios? {
        guard isatty(STDIN_FILENO) == 1 else { return nil }

        var original = termios()
        guard tcgetattr(STDIN_FILENO, &original) == 0 else {
            throw RunnerError.posix(operation: "tcgetattr", code: errno)
        }
        var raw = original
        cfmakeraw(&raw)
        // Let the guest handle terminal control characters, including Ctrl-C.
        guard tcsetattr(STDIN_FILENO, TCSANOW, &raw) == 0 else {
            throw RunnerError.posix(operation: "tcsetattr", code: errno)
        }
        return original
    }
}

private enum RunnerError: LocalizedError {
    case mainThreadRequired
    case invalidResources
    case runLoopStopped
    case interrupted(Int32)
    case posix(operation: String, code: Int32)

    var errorDescription: String? {
        switch self {
        case .mainThreadRequired:
            return "The virtual machine must be run on the main thread."
        case .invalidResources:
            return "The virtual machine needs a positive CPU count and a valid memory size."
        case .runLoopStopped:
            return "The console stopped before the virtual machine reported shutdown."
        case let .interrupted(signal):
            return "The virtual machine was stopped by host signal \(signal)."
        case let .posix(operation, code):
            return "\(operation): \(String(cString: strerror(code)))"
        }
    }
}
