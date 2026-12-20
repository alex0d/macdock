import XCTest
@testable import MacDockCore

final class CommandTests: XCTestCase {
    func testCreateAcceptsCustomRootAndResourceBounds() throws {
        let command = try Command.parse(["create", "lab", "--rootfs", "/tmp/my root", "--memory", "1024", "--cpus", "2", "--disk-size", "512"])
        XCTAssertEqual(command.name, "lab")
        XCTAssertEqual(command.rootfs, "/tmp/my root")
        XCTAssertEqual(command.memoryMiB, 1024)
        XCTAssertEqual(command.diskMiB, 512)
    }

    func testPSFilters() throws {
        XCTAssertFalse(try Command.parse(["ps"]).showAll)
        for flag in ["-a", "--all"] {
            XCTAssertTrue(try Command.parse(["ps", flag]).showAll)
            XCTAssertThrowsError(try Command.parse(["ps", flag, "extra"]))
            XCTAssertThrowsError(try Command.parse(["ls", flag]))
        }
        XCTAssertThrowsError(try Command.parse(["ps", "--unknown"]))
    }

    func testMalformedArgumentsAreRejected() {
        for arguments in [["create"], ["create", "../escape"], ["create", "lab", "--memory", "0"], ["create", "lab", "--cpus", "-1"], ["start", "lab", "--rootfs", "/tmp"], ["rm", "a", "b"], ["ls", "extra"], ["create", "lab", "--disk-size", "999999999999999999999"], ["create", "lab", "--memory", "512", "--memory", "256"]] {
            XCTAssertThrowsError(try Command.parse(arguments), "Accepted \(arguments)")
        }
    }

    func testExplicitLocationsAndHelp() throws {
        let command = try Command.parse(["--home", "/tmp/state", "--assets", "/tmp/assets", "start", "lab"])
        XCTAssertEqual(command.home, "/tmp/state")
        XCTAssertEqual(command.assets, "/tmp/assets")
        XCTAssertEqual(try Command.parse([]).verb, .help)
    }
}
