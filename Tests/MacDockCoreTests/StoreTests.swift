import XCTest
@testable import MacDockCore

final class StoreTests: XCTestCase {
    var folder: URL!
    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("macdock-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }
    override func tearDownWithError() throws { try FileManager.default.removeItem(at: folder) }

    func testInvalidNamesCannotEscapeStore() throws {
        let store = try ContainerStore(home: folder)
        for name in ["", ".", "..", "Lab", "../outside", "a/b", "a b", "-bad", String(repeating: "a", count: 64)] {
            XCTAssertThrowsError(try store.directory(for: name))
        }
        XCTAssertEqual(try store.directory(for: "lab-2").lastPathComponent, "lab-2")
    }

    func testLockPreventsConcurrentStartOrDeletion() throws {
        let first = try ContainerStore(home: folder)
        let second = try ContainerStore(home: folder)
        try first.withLock(name: "lab") {
            XCTAssertThrowsError(try second.withLock(name: "lab") {})
        }
        XCTAssertNoThrow(try second.withLock(name: "lab") {})
    }

    func testSymlinkContainerCannotBeRemoved() throws {
        let store = try ContainerStore(home: folder)
        let outside = folder.appendingPathComponent("precious")
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        let marker = outside.appendingPathComponent("keep")
        try Data("keep".utf8).write(to: marker)
        try FileManager.default.createSymbolicLink(at: store.directory(for: "escape"), withDestinationURL: outside)
        XCTAssertThrowsError(try store.remove(name: "escape"))
        XCTAssertTrue(FileManager.default.fileExists(atPath: marker.path))
    }

    func testHostRootIsRejectedBeforeImageCreation() throws {
        let store = try ContainerStore(home: folder.appendingPathComponent("state"))
        XCTAssertThrowsError(try store.create(name: "lab", assets: folder, rootfs: URL(fileURLWithPath: "/"), cpuCount: 2, memoryMiB: 512, diskMiB: 64, imageTool: URL(fileURLWithPath: "/usr/bin/false"))) { error in
            XCTAssertEqual((error as? MacDockError)?.message, "The source rootfs must not contain the macdock state directory")
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: try store.directory(for: "lab").path))
    }

    func testGuestAbsoluteDirectorySymlinkResolvesWithinRootfs() throws {
        let root = folder.appendingPathComponent("rootfs")
        try FileManager.default.createDirectory(at: root.appendingPathComponent("usr/bin"), withIntermediateDirectories: true)
        try Data("guest shell".utf8).write(to: root.appendingPathComponent("usr/bin/sh"))
        try FileManager.default.createSymbolicLink(atPath: root.appendingPathComponent("bin").path, withDestinationPath: "/usr/bin")
        XCTAssertEqual(try resolveGuestPath(root: root, path: "/bin/sh").path, root.appendingPathComponent("usr/bin/sh").path)
    }

    func testGuestSymlinkLoopIsRejected() throws {
        try FileManager.default.createSymbolicLink(atPath: folder.appendingPathComponent("loop").path, withDestinationPath: "/loop")
        XCTAssertThrowsError(try resolveGuestPath(root: folder, path: "/loop"))
    }

    func testSuccessfulCreateRejectsDuplicateAndCanBeRemoved() throws {
        let imageTool = URL(fileURLWithPath: "/opt/homebrew/opt/e2fsprogs/sbin/mke2fs")
        guard FileManager.default.isExecutableFile(atPath: imageTool.path) else { throw XCTSkip("e2fsprogs not installed") }
        let store = try ContainerStore(home: folder.appendingPathComponent("state"))
        let assets = folder.appendingPathComponent("assets")
        try FileManager.default.createDirectory(at: assets.appendingPathComponent("rootfs/bin"), withIntermediateDirectories: true)
        for name in ["kernel", "initramfs.gz", "rootfs/bin/sh"] {
            try Data("fixture".utf8).write(to: assets.appendingPathComponent(name))
        }
        try store.create(name: "lab", assets: assets, rootfs: nil, cpuCount: 2, memoryMiB: 512, diskMiB: 64, imageTool: imageTool)
        XCTAssertEqual(try store.load(name: "lab").diskMiB, 64)
        XCTAssertEqual(try store.list().map(\.name), ["lab"])
        XCTAssertThrowsError(try store.create(name: "lab", assets: assets, rootfs: nil, cpuCount: 2, memoryMiB: 512, diskMiB: 64, imageTool: imageTool))
        try store.remove(name: "lab")
        XCTAssertTrue(try store.list().isEmpty)
    }

    func testFailedImageCreationLeavesNoContainer() throws {
        let store = try ContainerStore(home: folder.appendingPathComponent("state"))
        let assets = folder.appendingPathComponent("assets")
        let rootfs = assets.appendingPathComponent("rootfs")
        try FileManager.default.createDirectory(at: rootfs.appendingPathComponent("bin"), withIntermediateDirectories: true)
        for name in ["kernel", "initramfs.gz", "rootfs/bin/sh"] {
            try Data("fixture".utf8).write(to: assets.appendingPathComponent(name))
        }
        XCTAssertThrowsError(try store.create(name: "lab", assets: assets, rootfs: nil, cpuCount: 2, memoryMiB: 512, diskMiB: 256, imageTool: URL(fileURLWithPath: "/usr/bin/false")))
        XCTAssertFalse(FileManager.default.fileExists(atPath: try store.directory(for: "lab").path))
        XCTAssertEqual(try store.list().count, 0)
    }
}
