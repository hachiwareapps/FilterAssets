import BlockerKit
import CryptoKit
import Foundation
import XCTest
#if canImport(Reproducer)
@testable import Reproducer
#elseif canImport(FilterAssetsUpdater)
@testable import FilterAssetsUpdater
#endif

/// Property-based regression tests for the published `checksums.sha256`.
///
/// Regression families: #42 (spaces in resource checksum paths), #43
/// (canonical runtime checksum paths), #30 (fail-closed compressed Content
/// Rule List validation).
///
/// A checksums file written in `shasum -a 256` format for a generated set of
/// resources must be accepted by both validators that read it, and any single
/// corrupted record (wrong digest, non-canonical path, duplicate) must be
/// rejected. Set `FILTERASSETS_PROPERTY_SEED` / `FILTERASSETS_PROPERTY_ITERATIONS`
/// to explore further.
final class ChecksumRecordPropertyTests: XCTestCase {
    private static let prefix = "Sources/FilterAssets/Resources/AdBlock/"
    private var temporaryDirectoryURL: URL!

    override func setUpWithError() throws {
        temporaryDirectoryURL = FileManager.default.temporaryDirectory.appendingPathComponent(
            "ChecksumRecordPropertyTests-\(UUID().uuidString)",
            isDirectory: true
        )
        try FileManager.default.createDirectory(at: temporaryDirectoryURL, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: temporaryDirectoryURL)
    }

    // MARK: - Generators

    private struct Random {
        var state: UInt64
        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }
        mutating func int(_ range: ClosedRange<Int>) -> Int {
            range.lowerBound + Int(next() % UInt64(range.count))
        }
        mutating func pick<T>(_ values: [T]) -> T { values[int(0...(values.count - 1))] }
    }

    private static var seed: UInt64 {
        ProcessInfo.processInfo.environment["FILTERASSETS_PROPERTY_SEED"].flatMap(UInt64.init) ?? 0xF11_7E12_2026_1201
    }

    private static var iterations: Int {
        30 * (ProcessInfo.processInfo.environment["FILTERASSETS_PROPERTY_ITERATIONS"].flatMap(Int.init) ?? 1)
    }

    private static let namePieces = ["adguard", "base", "_", "-", " ", "  ", "ads", "section", ".", "日本語", "é", "1", "(2)", "[x]", "+"]

    private static func contentRuleListNames(_ random: inout Random) -> [String] {
        var names = Set<String>()
        for _ in 0..<random.int(1...4) {
            var stem = (0..<random.int(1...5)).map { _ in random.pick(namePieces) }.joined()
            if stem.hasPrefix(".") { stem = "x" + stem }
            names.insert("ContentRuleList-\(stem).json")
        }
        return names.sorted()
    }

    private enum Mutation: CaseIterable {
        case digest, missingPrefix, dotSlashPrefix, dotSlashInside, parentHop, doubleSlash, absolute, otherDirectory, duplicate
    }

    private static func mutatedPath(_ path: String, _ mutation: Mutation) -> String? {
        let name = String(path.dropFirst(prefix.count))
        switch mutation {
        case .missingPrefix: return name
        case .dotSlashPrefix: return "./" + path
        case .dotSlashInside: return prefix + "./" + name
        case .parentHop: return prefix + "../AdBlock/" + name
        case .doubleSlash: return prefix.dropLast() + "//" + name
        case .absolute: return "/" + path
        case .otherDirectory: return "unrelated/" + name
        case .digest, .duplicate: return nil
        }
    }

    // MARK: - Fixture

    private struct Fixture {
        var resourcesDirectoryURL: URL
        var checksumsFileURL: URL
        /// `shasum -a 256` style lines: digest, two spaces, package path.
        var records: [(digest: String, path: String)]

        func write(_ records: [(digest: String, path: String)]) throws {
            try (records.map { "\($0.digest)  \($0.path)" }.joined(separator: "\n") + "\n")
                .write(to: checksumsFileURL, atomically: true, encoding: .utf8)
        }
    }

    private func makeFixture(index: Int, names: [String], random: inout Random) throws -> Fixture {
        let root = temporaryDirectoryURL.appendingPathComponent("case-\(index)", isDirectory: true)
        let inputURL = root.appendingPathComponent("input", isDirectory: true)
        let resourcesURL = root.appendingPathComponent("Resources/AdBlock", isDirectory: true)
        let runtimeInputURL = root.appendingPathComponent("runtime-input", isDirectory: true)
        for url in [inputURL, resourcesURL, runtimeInputURL] {
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        }

        var records: [(digest: String, path: String)] = []
        for name in names {
            let data = Data("[{\"trigger\":{\"url-filter\":\"\(random.int(0...999))\"},\"action\":{\"type\":\"block\"}}]".utf8)
            try data.write(to: inputURL.appendingPathComponent(name))
            records.append((Self.sha256Hex(data), Self.prefix + name))
        }
        try ContentRuleListResourceCompressor.compress(inputDirectoryURL: inputURL, outputDirectoryURL: resourcesURL)

        let encoder = JSONEncoder()
        let runtimeConfig = RuntimeConfig(
            cosmeticRules: [
                RuntimeCosmeticRule(
                    selector: ".fixture-\(random.int(0...999))",
                    kind: .extended,
                    domains: RuntimeDomainCondition(includeDomains: ["example.com"])
                )
            ]
        )
        try encoder.encode(runtimeConfig).write(
            to: runtimeInputURL.appendingPathComponent("adguard_japanese_fixture.runtime-config.json")
        )
        try RuntimeArtifactGenerator.generate(
            profileID: "adguard-japanese",
            inputPrefix: "adguard_japanese_",
            inputDirectoryURL: runtimeInputURL,
            outputDirectoryURL: resourcesURL,
            reportDirectoryURL: root.appendingPathComponent("reports", isDirectory: true)
        )
        for url in try FileManager.default.contentsOfDirectory(at: resourcesURL, includingPropertiesForKeys: nil)
        where url.pathExtension == "js" || url.lastPathComponent == RuntimeArtifactGenerator.manifestFileName {
            records.append((Self.sha256Hex(try Data(contentsOf: url)), Self.prefix + url.lastPathComponent))
        }
        records.sort { $0.path < $1.path }

        let fixture = Fixture(
            resourcesDirectoryURL: resourcesURL,
            checksumsFileURL: root.appendingPathComponent("checksums.sha256"),
            records: records
        )
        try fixture.write(records)
        return fixture
    }

    private static func validateBoth(_ fixture: Fixture) -> (runtime: Error?, contentRuleLists: Error?) {
        let runtime = Result {
            try RuntimeArtifactValidator.validate(
                resourcesDirectoryURL: fixture.resourcesDirectoryURL,
                checksumsFileURL: fixture.checksumsFileURL
            )
        }
        let contentRuleLists = Result {
            try ContentRuleListResourceCompressor.validate(
                resourcesDirectoryURL: fixture.resourcesDirectoryURL,
                checksumsFileURL: fixture.checksumsFileURL
            )
        }
        func error(_ result: Result<Void, Error>) -> Error? {
            if case let .failure(error) = result { return error }
            return nil
        }
        return (error(runtime), error(contentRuleLists))
    }

    // MARK: - Properties

    func testGeneratedChecksumsAreAcceptedByBothValidators() throws {
        var random = Random(state: Self.seed)
        for index in 0..<Self.iterations {
            let names = Self.contentRuleListNames(&random)
            let fixture = try makeFixture(index: index, names: names, random: &random)
            let (runtime, contentRuleLists) = Self.validateBoth(fixture)
            XCTAssertNil(runtime, "seed \(Self.seed) case \(index) names \(names): \(runtime?.localizedDescription ?? "")")
            XCTAssertNil(
                contentRuleLists,
                "seed \(Self.seed) case \(index) names \(names): \(contentRuleLists?.localizedDescription ?? "")"
            )
        }
    }

    func testAnySingleCorruptedRecordIsRejected() throws {
        var random = Random(state: Self.seed ^ 0xC0FFEE)
        for index in 0..<Self.iterations {
            let names = Self.contentRuleListNames(&random)
            let fixture = try makeFixture(index: index, names: names, random: &random)
            let target = random.int(0...(fixture.records.count - 1))
            let mutation = random.pick(Mutation.allCases)
            var records = fixture.records
            let original = records[target]
            switch mutation {
            case .digest:
                let digest = Array(original.digest)
                let position = random.int(0...(digest.count - 1))
                var mutated = digest
                mutated[position] = digest[position] == "0" ? "1" : "0"
                records[target].digest = String(mutated)
            case .duplicate:
                records.insert(original, at: random.int(0...records.count))
            default:
                records[target].path = Self.mutatedPath(original.path, mutation)!
            }
            try fixture.write(records)

            let (runtime, contentRuleLists) = Self.validateBoth(fixture)
            let isContentRuleList = original.path.hasSuffix(".json")
                && !original.path.hasSuffix(RuntimeArtifactGenerator.manifestFileName)
            let description = "seed \(Self.seed) case \(index): \(mutation) of \(original.path)"
            if isContentRuleList {
                XCTAssertNotNil(contentRuleLists, description)
            } else {
                XCTAssertNotNil(runtime, description)
            }
            // Path corruption of any record makes the whole file non-canonical
            // for the Content Rule List validator, which reads every line.
            if mutation != .digest, mutation != .duplicate || isContentRuleList {
                XCTAssertNotNil(contentRuleLists, description + " (Content Rule List validator)")
            }
        }
    }

    private static func sha256Hex(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}

private extension Result where Success == Void, Failure == Error {
    init(_ body: () throws -> Void) {
        do {
            try body()
            self = .success(())
        } catch {
            self = .failure(error)
        }
    }
}
