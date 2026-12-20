import Foundation
import Darwin

public struct ContainerConfiguration: Codable {
    public let name: String
    public let architecture: String
    public let cpuCount: Int
    public let memoryMiB: Int
    public let diskMiB: Int
    public let createdAt: Date
}

public final class ContainerStore {
    public let home: URL
    private let fileManager = FileManager.default
    private var containers: URL { home.appendingPathComponent("containers", isDirectory: true) }
    private var locks: URL { home.appendingPathComponent("locks", isDirectory: true) }

    public init(home: URL) throws {
        self.home = home.standardizedFileURL.resolvingSymlinksInPath()
        for folder in [self.home, containers, locks] {
            if FileManager.default.fileExists(atPath: folder.path) {
                try Self.requireDirectory(folder)
            } else {
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            }
        }
    }

    public func directory(for name: String) throws -> URL {
        try validateName(name)
        return containers.appendingPathComponent(name, isDirectory: true)
    }

    // Keep lock files outside container directories and never unlink them: replacing
    // a locked inode would allow another process to bypass the advisory lock.
    public func withLock<T>(name: String, _ operation: () throws -> T) throws -> T {
        try validateName(name)
        let path = locks.appendingPathComponent(name + ".lock").path
        let descriptor = open(path, O_CREAT | O_RDWR | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else { throw MacDockError("Cannot open lock for \(name): \(String(cString: strerror(errno)))") }
        defer { close(descriptor) }
        guard flock(descriptor, LOCK_EX | LOCK_NB) == 0 else { throw MacDockError("\(name) is running or busy") }
        defer { flock(descriptor, LOCK_UN) }
        return try operation()
    }

    // Only start holds this lock. The lifecycle lock also covers create and rm.
    // Darwin releases both automatically if the foreground process exits.
    private func sessionDescriptor(name: String) throws -> Int32 {
        let path = try directory(for: name).appendingPathComponent("config.json").path
        let fd = open(path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        return fd
    }

    public func withSession(name: String, run: (ContainerConfiguration) throws -> Void) throws {
        try withLock(name: name) {
            let configuration = try load(name: name)
            let fd = try sessionDescriptor(name: name)
            defer { close(fd) }
            guard flock(fd, LOCK_EX) == 0 else { throw MacDockError("Cannot lock session") }
            try run(configuration)
        }
    }

    public func isRunning(name: String) throws -> Bool {
        let fd = try sessionDescriptor(name: name)
        defer { close(fd) }
        if flock(fd, LOCK_SH | LOCK_NB) == 0 { return false }
        guard errno == EWOULDBLOCK else { throw MacDockError("Cannot read session status") }
        return true
    }

    public func create(name: String, assets: URL, rootfs: URL?, cpuCount: Int, memoryMiB: Int, diskMiB: Int, imageTool: URL) throws {
        try withLock(name: name) {
            try validateResources(cpuCount: cpuCount, memoryMiB: memoryMiB, diskMiB: diskMiB)
            let destination = try directory(for: name)
            guard !exists(destination) else { throw MacDockError("Container already exists: \(name)") }
            let source = (rootfs ?? assets.appendingPathComponent("rootfs")).standardizedFileURL.resolvingSymlinksInPath()
            try Self.requireDirectory(source)
            // Avoid recursively copying the output image into itself.
            var relationship = FileManager.URLRelationship.other
            try fileManager.getRelationship(&relationship, ofDirectoryAt: source, toItemAt: containers)
            guard relationship == .other else {
                throw MacDockError("The source rootfs must not contain the macdock state directory")
            }
            // Linux absolute symlinks resolve inside the guest, not on the Mac.
            try Self.requireRegularFile(resolveGuestPath(root: source, path: "/bin/sh"))
            for filename in ["kernel", "initramfs.gz"] {
                try Self.requireRegularFile(assets.appendingPathComponent(filename))
            }
            guard fileManager.isExecutableFile(atPath: imageTool.path) else { throw MacDockError("mke2fs is unavailable; install e2fsprogs") }
            let staging = containers.appendingPathComponent(".creating-\(UUID().uuidString)")
            try fileManager.createDirectory(at: staging, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            defer { try? fileManager.removeItem(at: staging) }
            for filename in ["kernel", "initramfs.gz"] {
                try fileManager.copyItem(at: assets.appendingPathComponent(filename), to: staging.appendingPathComponent(filename))
            }
            let builder = Process()
            builder.executableURL = imageTool
            builder.arguments = ["-q", "-t", "ext4", "-F", "-L", "macdock-root", "-E", "root_owner=0:0", "-d", source.path, staging.appendingPathComponent("rootfs.ext4").path, "\(diskMiB)M"]
            builder.standardInput = FileHandle.nullDevice
            builder.standardOutput = FileHandle.standardError
            try builder.run()
            builder.waitUntilExit()
            guard builder.terminationReason == .exit, builder.terminationStatus == 0 else { throw MacDockError("Creating the ext4 image failed (status \(builder.terminationStatus))") }
            let configuration = ContainerConfiguration(name: name, architecture: Self.hostArchitecture, cpuCount: cpuCount, memoryMiB: memoryMiB, diskMiB: diskMiB, createdAt: Date())
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try encoder.encode(configuration).write(to: staging.appendingPathComponent("config.json"), options: .atomic)
            try fileManager.moveItem(at: staging, to: destination)
        }
    }

    public func load(name: String) throws -> ContainerConfiguration {
        let folder = try directory(for: name)
        try Self.requireDirectory(folder)
        for filename in ["config.json", "kernel", "initramfs.gz", "rootfs.ext4"] { try Self.requireRegularFile(folder.appendingPathComponent(filename)) }
        let configuration = try JSONDecoder().decode(ContainerConfiguration.self, from: Data(contentsOf: folder.appendingPathComponent("config.json")))
        guard configuration.name == name else { throw MacDockError("Container configuration has a different name") }
        guard configuration.architecture == Self.hostArchitecture else { throw MacDockError("Container architecture does not match this Mac") }
        try validateResources(cpuCount: configuration.cpuCount, memoryMiB: configuration.memoryMiB, diskMiB: configuration.diskMiB)
        return configuration
    }

    public func remove(name: String) throws {
        try withLock(name: name) {
            let folder = try directory(for: name)
            try Self.requireDirectory(folder)
            try fileManager.removeItem(at: folder)
        }
    }

    public func list() throws -> [ContainerConfiguration] {
        let folders = try fileManager.contentsOfDirectory(at: containers, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])
        return try folders.sorted { $0.lastPathComponent < $1.lastPathComponent }.map { try load(name: $0.lastPathComponent) }
    }

    public static var hostArchitecture: String {
        #if arch(arm64)
        return "aarch64"
        #else
        return "x86_64"
        #endif
    }

    private func exists(_ url: URL) -> Bool {
        (try? fileManager.attributesOfItem(atPath: url.path)) != nil
    }
    private static func requireDirectory(_ url: URL) throws {
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        guard attributes[.type] as? FileAttributeType == .typeDirectory else { throw MacDockError("Expected a real directory, not a symlink: \(url.path)") }
    }
    private static func requireRegularFile(_ url: URL) throws {
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        guard attributes[.type] as? FileAttributeType == .typeRegular, (attributes[.size] as? NSNumber)?.int64Value ?? 0 > 0 else {
            throw MacDockError("Missing or invalid file: \(url.path)")
        }
    }
}

// Resolve absolute symlinks as Linux would after chroot, never against macOS /.
func resolveGuestPath(root: URL, path: String) throws -> URL {
    var pending = path.split(separator: "/").map(String.init)
    var resolved: [String] = []
    var followedLinks = 0
    while !pending.isEmpty {
        let component = pending.removeFirst()
        if component == "." { continue }
        if component == ".." { if !resolved.isEmpty { resolved.removeLast() }; continue }
        let candidate = (resolved + [component]).reduce(root) { $0.appendingPathComponent($1) }
        let attributes = try FileManager.default.attributesOfItem(atPath: candidate.path)
        if attributes[.type] as? FileAttributeType == .typeSymbolicLink {
            followedLinks += 1
            guard followedLinks <= 40 else { throw MacDockError("Too many rootfs symlinks resolving \(path)") }
            let target = try FileManager.default.destinationOfSymbolicLink(atPath: candidate.path)
            if target.hasPrefix("/") { resolved = [] }
            pending = target.split(separator: "/").map(String.init) + pending
        } else {
            resolved.append(component)
        }
    }
    return resolved.reduce(root) { $0.appendingPathComponent($1) }
}
