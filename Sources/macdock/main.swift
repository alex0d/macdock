import Foundation
import Darwin
import MacDockCore

let usage = """
macdock — small Linux environments on macOS

Usage:
  macdock [--home PATH] [--assets PATH] create NAME [options]
  macdock [--home PATH] start NAME
  macdock [--home PATH] rm NAME
  macdock [--home PATH] ps [-a | --all]  Active sessions, or all with status
  macdock [--home PATH] ls
  macdock help

Create options:
  --rootfs PATH     Import a Linux rootfs directory containing /bin/sh
  --cpus N         Virtual CPUs (default: 2)
  --memory MiB     Guest memory (default: 512)
  --disk-size MiB  Persistent ext4 disk (default: 256)

Start attaches this terminal. Type exit or Ctrl-D to stop the guest.
There is no detach, exec, networking, registry or background daemon.
State: MACDOCK_HOME or ~/.macdock. Assets: MACDOCK_ASSETS or project assets/.
Run scripts/bootstrap.py once and make build before starting a VM.
"""

func assetDirectory(explicit: String?) throws -> URL {
    if let explicit { return URL(fileURLWithPath: explicit, isDirectory: true) }
    if let configured = ProcessInfo.processInfo.environment["MACDOCK_ASSETS"] {
        return URL(fileURLWithPath: configured, isDirectory: true)
    }
    var candidates = [URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent("assets")]
    if var executable = Bundle.main.executableURL?.resolvingSymlinksInPath().deletingLastPathComponent() {
        for _ in 0..<5 {
            candidates.append(executable.appendingPathComponent("assets"))
            executable.deleteLastPathComponent()
        }
    }
    guard let found = candidates.first(where: { FileManager.default.fileExists(atPath: $0.appendingPathComponent("kernel").path) }) else {
        throw MacDockError("Boot assets not found. Run python3 scripts/bootstrap.py in the project, or pass --assets PATH.")
    }
    return found
}

func imageBuilder() throws -> URL {
    let candidates = [ProcessInfo.processInfo.environment["MACDOCK_MKE2FS"], "/opt/homebrew/opt/e2fsprogs/sbin/mke2fs", "/usr/local/opt/e2fsprogs/sbin/mke2fs"].compactMap { $0 }
    guard let path = candidates.first(where: { FileManager.default.isExecutableFile(atPath: $0) }) else {
        throw MacDockError("mke2fs not found. Run brew install e2fsprogs, or set MACDOCK_MKE2FS to its absolute path.")
    }
    return URL(fileURLWithPath: path)
}

do {
    let command = try Command.parse(Array(CommandLine.arguments.dropFirst()))
    if command.verb == .help { print(usage); exit(0) }
    #if !arch(arm64)
    throw MacDockError("This prototype ships an aarch64 guest and requires an Apple Silicon Mac.")
    #endif
    let home = command.home ?? ProcessInfo.processInfo.environment["MACDOCK_HOME"] ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".macdock").path
    let store = try ContainerStore(home: URL(fileURLWithPath: home, isDirectory: true))
    switch command.verb {
    case .create:
        let name = command.name!
        try store.create(name: name, assets: assetDirectory(explicit: command.assets), rootfs: command.rootfs.map { URL(fileURLWithPath: $0, isDirectory: true) }, cpuCount: command.cpuCount, memoryMiB: command.memoryMiB, diskMiB: command.diskMiB, imageTool: imageBuilder())
        print("Created \(name).")
    case .start:
        let name = command.name!
        try store.withSession(name: name) { configuration in
            let folder = try store.directory(for: name)
            print("Starting \(name). Type exit to stop the guest.")
            fflush(stdout)
            try VirtualMachineRunner().run(kernel: folder.appendingPathComponent("kernel"), initrd: folder.appendingPathComponent("initramfs.gz"), disk: folder.appendingPathComponent("rootfs.ext4"), cpuCount: configuration.cpuCount, memoryMiB: configuration.memoryMiB)
        }
        print("\nStopped \(name). Files are preserved.")
    case .rm:
        try store.remove(name: command.name!)
        print("Removed \(command.name!).")
    case .ps:
        let entries = try store.list()
        let width = max(4, entries.map { $0.name.count }.max() ?? 0)
        func column(_ name: String) -> String {
            name.padding(toLength: width, withPad: " ", startingAt: 0)
        }
        print("\(column("NAME"))  STATUS   CPUS  MEMORY (MiB)  DISK (MiB)")
        for entry in entries {
            let running = try store.isRunning(name: entry.name)
            guard running || command.showAll else { continue }
            let status = running ? "running" : "stopped"
            print("\(column(entry.name))  \(status)  \(entry.cpuCount)     \(entry.memoryMiB)           \(entry.diskMiB)")
        }
    case .ls:
        let entries = try store.list()
        if entries.isEmpty { print("No containers.") }
        else {
            print("NAME\tARCH\tCPUS\tMEMORY MiB\tDISK MiB")
            for entry in entries { print("\(entry.name)\t\(entry.architecture)\t\(entry.cpuCount)\t\(entry.memoryMiB)\t\(entry.diskMiB)") }
        }
    case .help: break
    }
} catch {
    FileHandle.standardError.write(Data("macdock: \(error.localizedDescription)\n".utf8))
    exit(1)
}
