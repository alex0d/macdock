import Foundation

public struct MacDockError: LocalizedError {
    public let message: String
    public init(_ message: String) { self.message = message }
    public var errorDescription: String? { message }
}

public struct Command {
    public enum Verb: String { case create, start, rm, ls, ps, help }
    public var verb: Verb = .help
    public var showAll = false
    public var name: String?
    public var home: String?
    public var assets: String?
    public var rootfs: String?
    public var cpuCount = 2
    public var memoryMiB = 512
    public var diskMiB = 256

    public static func parse(_ arguments: [String]) throws -> Command {
        var result = Command()
        var index = 0
        var seen = Set<String>()
        func takeValue(_ option: String) throws -> String {
            guard seen.insert(option).inserted else { throw MacDockError("Repeated option: \(option)") }
            index += 1
            guard index < arguments.count, !arguments[index].hasPrefix("--") else {
                throw MacDockError("Missing value for \(option)")
            }
            let value = arguments[index]
            index += 1
            return value
        }
        while index < arguments.count, ["--home", "--assets"].contains(arguments[index]) {
            let option = arguments[index]
            let value = try takeValue(option)
            if option == "--home" { result.home = value } else { result.assets = value }
        }
        guard index < arguments.count else { return result }
        let verb = arguments[index]
        if ["-h", "--help"].contains(verb) { result.verb = .help }
        else if let parsed = Verb(rawValue: verb) { result.verb = parsed }
        else { throw MacDockError("Unknown command: \(verb). Run macdock help.") }
        index += 1
        if result.verb == .ps, index < arguments.count, ["-a", "--all"].contains(arguments[index]) {
            result.showAll = true
            index += 1
        }
        if [.create, .start, .rm].contains(result.verb) {
            guard index < arguments.count else { throw MacDockError("\(verb) requires a name") }
            try validateName(arguments[index])
            result.name = arguments[index]
            index += 1
        }
        while index < arguments.count {
            let option = arguments[index]
            guard result.verb == .create, ["--rootfs", "--cpus", "--memory", "--disk-size"].contains(option) else {
                throw MacDockError("Unexpected argument: \(option)")
            }
            let value = try takeValue(option)
            if option == "--rootfs" { result.rootfs = value; continue }
            guard let number = Int(value) else { throw MacDockError("\(option) requires an integer") }
            switch option {
            case "--cpus": result.cpuCount = number
            case "--memory": result.memoryMiB = number
            default: result.diskMiB = number
            }
        }
        try validateResources(cpuCount: result.cpuCount, memoryMiB: result.memoryMiB, diskMiB: result.diskMiB)
        return result
    }
}

public func validateName(_ name: String) throws {
    guard name.range(of: "^[a-z0-9][a-z0-9_-]{0,62}$", options: .regularExpression) != nil else {
        throw MacDockError("Use a name of 1–63 lowercase ASCII letters, digits, underscores or hyphens, starting with a letter or digit.")
    }
}

public func validateResources(cpuCount: Int, memoryMiB: Int, diskMiB: Int) throws {
    guard (1...32).contains(cpuCount) else { throw MacDockError("CPU count must be between 1 and 32") }
    guard (256...65536).contains(memoryMiB) else { throw MacDockError("Memory must be between 256 and 65536 MiB") }
    guard (64...65536).contains(diskMiB) else { throw MacDockError("Disk size must be between 64 and 65536 MiB") }
}
