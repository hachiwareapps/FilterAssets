import Foundation
import XCTest
#if canImport(Reproducer)
@testable import Reproducer
#elseif canImport(FilterAssetsUpdater)
@testable import FilterAssetsUpdater
#endif

final class SourceManifestPlanTests: XCTestCase {
    private let commit = String(repeating: "a", count: 40)

    func testPlanListsOneLinePerIncludedDirectory() throws {
        let lines = try plan([
            source(id: "adguard", url: "https://github.com/AdguardTeam/FiltersRegistry/", commit: commit.uppercased(), directories: [
                ("filters/filter_2_Base", "base"),
                ("filters/filter_3_Spyware", "privacy")
            ])
        ])

        XCTAssertEqual(lines, [
            "adguard\thttps://github.com/AdguardTeam/FiltersRegistry/archive/\(commit).zip\tfilters/filter_2_Base\tbase",
            "adguard\thttps://github.com/AdguardTeam/FiltersRegistry/archive/\(commit).zip\tfilters/filter_3_Spyware\tprivacy"
        ])
    }

    func testDuplicateSourceIDsAndOutputPrefixesAreRejected() {
        XCTAssertThrowsError(try plan([
            source(id: "a", directories: [("one", "one")]),
            source(id: "a", directories: [("two", "two")])
        ]))
        XCTAssertThrowsError(try plan([
            source(id: "a", directories: [("one", "same")]),
            source(id: "b", directories: [("two", "same")])
        ]))
    }

    func testUnsafeIdentifiersAreRejected() {
        for identifier in ["", ".", "..", "a/b", "a b", "a\tb", "a\nb"] {
            XCTAssertThrowsError(try plan([source(id: identifier)]), "source id \(identifier.debugDescription)")
            XCTAssertThrowsError(
                try plan([source(directories: [("filters", identifier)])]),
                "output prefix \(identifier.debugDescription)"
            )
        }
    }

    func testUnsafeIncludedDirectoriesAreRejected() {
        for path in ["", "/etc", "../outside", "filters/../../outside", "a\tb", "a\nb"] {
            XCTAssertThrowsError(
                try plan([source(directories: [(path, "out")])]),
                "included directory \(path.debugDescription)"
            )
        }
    }

    func testRepositoryURLAndCommitMustBeSafe() {
        let badURLs = [
            "http://github.com/a/b",
            "not a url",
            "https://github.com/a/b\tinjected",
            "https://github.com/a/b\ninjected",
            "https://github.com/a/b c"
        ]
        for url in badURLs {
            XCTAssertThrowsError(try plan([source(url: url)]), "url \(url.debugDescription)")
        }
        for badCommit in ["", String(repeating: "a", count: 39), String(repeating: "g", count: 40), "main"] {
            XCTAssertThrowsError(try plan([source(commit: badCommit)]), "commit \(badCommit.debugDescription)")
        }
    }

    private func source(
        id: String = "src",
        url: String = "https://github.com/example/filters",
        commit: String? = nil,
        directories: [(String, String)] = [("filters", "out")]
    ) -> [String: Any] {
        [
            "id": id,
            "upstreamURL": url,
            "commit": commit ?? self.commit,
            "includedDirectories": directories.map { ["path": $0.0, "outputPrefix": $0.1] }
        ]
    }

    private func plan(_ sources: [[String: Any]]) throws -> [String] {
        let data = try JSONSerialization.data(withJSONObject: ["sources": sources])
        return try SourceManifestPlan.planLines(manifestData: data)
    }
}
