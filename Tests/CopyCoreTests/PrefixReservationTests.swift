import XCTest
@testable import CopyCore

final class PrefixReservationTests: XCTestCase {
    func testVerifiedEntriesDoNotReserveSpaceAgainWhenPrefixPolicyIsDefault() throws {
        let fs = try TestFiles()
        let source = try fs.file("source/dir/a", Data("payload".utf8))
        let manifest = try ManifestBuilder().build([SourceSelection(root: try fs.directory("source/dir"))])
        let destination = try fs.directory("target")
        _ = try fs.file("target/dir/a", Data("other".utf8))
        let entry = try XCTUnwrap(manifest.entries.first { $0.kind == .file })
        let all = try Preflight.remainingWriteBytes(manifest: manifest, destination: destination, prefixOnConflict: true)
        let verified = try Preflight.remainingWriteBytes(manifest: manifest, destination: destination, prefixOnConflict: true, verifiedEntryIDs: [entry.id])
        XCTAssertGreaterThan(all, 0, "unverified existing targets may need a prefixed full write")
        XCTAssertEqual(verified, 0, "an already verified entry whose target still exists needs no new space")
        let resumed = try Preflight.remainingWriteBytes(manifest: manifest, destination: destination, resumableBytes: [entry.id: 4], prefixOnConflict: true)
        XCTAssertEqual(resumed, entry.size - 4, "a resumable partial must reduce the prefixed write reservation")
        _ = source
    }
    func testPrefixReservationChecksActualPrefixedTargetPath() throws {
        let fs = try TestFiles()
        _ = try fs.file("source/dir/a", Data("payload".utf8))
        let manifest = try ManifestBuilder().build([SourceSelection(root: try fs.directory("source/dir"))])
        let entry = try XCTUnwrap(manifest.entries.first { $0.kind == .file })
        let destination = try fs.directory("target")
        _ = try fs.file("target/dir/a", Data("other".utf8))
        let paths = [entry.id: "dir/prefix_a"]
        let missing = try Preflight.remainingWriteBytes(manifest: manifest, destination: destination, prefixOnConflict: true,
                                                        verifiedEntryIDs: [entry.id], verifiedTargetPaths: paths)
        XCTAssertEqual(missing, entry.size, "original same-name file exists but the prefixed copy is gone")
        _ = try fs.file("target/dir/prefix_a", Data("payload".utf8))
        let present = try Preflight.remainingWriteBytes(manifest: manifest, destination: destination, prefixOnConflict: true,
                                                        verifiedEntryIDs: [entry.id], verifiedTargetPaths: paths)
        XCTAssertEqual(present, 0)
    }
}
