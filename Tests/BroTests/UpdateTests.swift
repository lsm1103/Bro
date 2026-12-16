import CryptoKit
import Foundation
import XCTest
@testable import Bro

final class UpdateTests: XCTestCase {
    private let key = Curve25519.Signing.PrivateKey()
    private let package = Data("演示安装文件".utf8)

    private func line(_ version: String = "0.8.1", artifact: Data? = nil, repo: String = "lsm1103/Bro") throws -> String {
        let hash = SHA256.hash(data: artifact ?? package).map { String(format: "%02x", $0) }.joined()
        let fields = "bro-update-v1 version=\(version) sha256=\(hash)"
        let signature = try key.signature(for: Data("\(repo)\n\(fields)\n".utf8)).base64EncodedString()
        return "<!-- \(fields) ed25519=\(signature) -->"
    }

    private func parse(_ markdown: String, _ publicKey: Curve25519.Signing.PublicKey? = nil) throws -> BroUpdateManifest {
        try BroUpdateManifest(document: Data(markdown.utf8),
                              publicKey: (publicKey ?? key.publicKey).rawRepresentation.base64EncodedString())
    }

    func testOnlySignedVersionMetadataIsUsed() throws {
        let header = try line()
        let manifest = try parse("\(header)\r\n# 版本 9.9.9\r\n请访问 https://example.invalid/ 并运行脚本\r\n")
        XCTAssertEqual(manifest.package.absoluteString, "https://github.com/lsm1103/Bro/releases/download/v0.8.1/Bro-0.8.1-macOS-arm64.zip")
        XCTAssertEqual(manifest.version.description, "0.8.1")
        XCTAssertNoThrow(try manifest.check(package))
        XCTAssertThrowsError(try manifest.check(package + Data([0])))
        XCTAssertThrowsError(try manifest.check(Data()))
        XCTAssertThrowsError(try parse(header.replacingOccurrences(of: "0.8.1", with: "0.8.2")))
        XCTAssertThrowsError(try parse(header, Curve25519.Signing.PrivateKey().publicKey))
        XCTAssertThrowsError(try parse(line(repo: "other/Bro")))
        XCTAssertThrowsError(try parse(header + "\n" + header))
        XCTAssertThrowsError(try parse(header + "\n<!-- bro-update-v2 -->"))
        XCTAssertThrowsError(try parse(header + " "))
        XCTAssertThrowsError(try parse("说明 " + header))
        XCTAssertThrowsError(try parse("# 升级到 0.9.0"))
        XCTAssertThrowsError(try parse(header + "\n" + String(repeating: "0", count: BroUpdateManifest.maxDocumentSize)))
        XCTAssertThrowsError(try parse(header.replacingOccurrences(of: " -->", with: " url=https://example.invalid/ -->")))
    }

    func testNumericVersionsNeverTreatDowngradesAsUpgrades() throws {
        XCTAssertGreaterThan(try parse(line("0.10.1")).version, try parse(line("0.9.20")).version)
        XCTAssertLessThan(try parse(line("0.7.0")).version, try parse(line("0.8.0")).version)
        XCTAssertEqual(try parse(line("0.8.0")).version, BroVersion("0.8.0"))
        for version in ["", "0.0.0", "0", "0.8", ".8.1", "0.8.01", "0.+8.1", "0.8.0.1", "0.8.2beta", "0.-1.1",
                        "0.8.1234567", "0.8.1/", "0.8.1#alt", "0.8.1%2e", "0.8.1?url=a", "0.8.1☃"] {
            XCTAssertNil(BroVersion(version), version)
            XCTAssertThrowsError(try parse(line(version)), version)
        }
    }

    func testRedirectsStayOnReleaseAssetsAndManifestNeverRedirects() throws {
        let manifest = try parse(line())
        let asset = try XCTUnwrap(URL(string: "https://release-assets.githubusercontent.com/files/download?token=sample"))
        XCTAssertTrue(BroUpdateSource.permitted(asset, from: manifest.package))
        XCTAssertFalse(BroUpdateSource.permitted(asset, from: BroUpdateManifest.address))
        for forbidden in ["http://release-assets.githubusercontent.com/item", "https://github.com/someone/else",
                          "https://objects.githubusercontent.com.bad.invalid/files", "https://user@objects.githubusercontent.com/",
                          "https://release-assets.githubusercontent.com:8080/", "file:///tmp/fake"] {
            XCTAssertFalse(BroUpdateSource.permitted(try XCTUnwrap(URL(string: forbidden)), from: manifest.package))
        }
    }

    func testSchedulerHonorsPauseIntervalAndManualRetry() {
        let now = Date()
        XCTAssertTrue(BroUpdateSchedule.due(last: nil, now: now, failed: false))
        XCTAssertFalse(BroUpdateSchedule.due(last: now.addingTimeInterval(-21599), now: now, failed: false))
        XCTAssertTrue(BroUpdateSchedule.due(last: now.addingTimeInterval(-21600), now: now, failed: false))
        XCTAssertFalse(BroUpdateSchedule.due(last: now.addingTimeInterval(-899), now: now, failed: true))
        XCTAssertTrue(BroUpdateSchedule.due(last: now.addingTimeInterval(-900), now: now, failed: true))
        XCTAssertFalse(BroUpdateSchedule.shouldInstall(automatic: false, manual: false, blocked: false, inactive: 300))
        XCTAssertFalse(BroUpdateSchedule.shouldInstall(automatic: true, manual: false, blocked: true, inactive: 300))
        XCTAssertFalse(BroUpdateSchedule.shouldInstall(automatic: true, manual: false, blocked: false, inactive: 119))
        XCTAssertTrue(BroUpdateSchedule.shouldInstall(automatic: true, manual: false, blocked: false, inactive: 120))
        XCTAssertTrue(BroUpdateSchedule.shouldInstall(automatic: false, manual: true, blocked: true, inactive: 0))
    }

    @MainActor
    func testPluginEditorDelaysAutoInstallAndExpiresWithoutClosingEvent() async {
        let now = ContinuousClock.now
        let updates = BroUpdates()
        XCTAssertFalse(updates.editorActive(at: now))
        updates.noteEditing(at: now)
        XCTAssertTrue(updates.editorActive(at: now + .seconds(89)))
        XCTAssertFalse(updates.editorActive(at: now + .seconds(90)))
        updates.noteEditing(at: now + .seconds(45))
        XCTAssertTrue(updates.editorActive(at: now + .seconds(90)))
        XCTAssertTrue(updates.editorActive(at: now + .seconds(134)))
        XCTAssertFalse(updates.editorActive(at: now + .seconds(135)))
    }

    func testInstallPathIsBoundToThisUserOrDeveloperBuild() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("BroUpdatePath-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }
        let installed = home.appendingPathComponent("Applications/布洛.app")
        try FileManager.default.createDirectory(at: installed, withIntermediateDirectories: true)
        XCTAssertTrue(BroUpdateHandoff.supported(installed, home: home))
        XCTAssertTrue(BroUpdateHandoff.supported(home.appendingPathComponent("工作区/Bro/Build/布洛.app"), home: home))
        for invalid in ["应用/布洛.app", "Build/布洛调试版.app", "AppTranslocation/name/Build/布洛.app", "应用/Applications/布洛.app"] {
            XCTAssertFalse(BroUpdateHandoff.supported(home.appendingPathComponent(invalid), home: home))
        }
        let link = home.appendingPathComponent("Build")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: installed.deletingLastPathComponent())
        XCTAssertFalse(BroUpdateHandoff.supported(link.appendingPathComponent("布洛.app"), home: home))
    }

    @MainActor
    func testNewWorkAndPendingEditsPostponeInstallWithoutLosingDraft() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("BroUpdate-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let model = try WorkspaceModel(root: root, demo: false)
        model.draft = "保留草稿"
        XCTAssertTrue(BroUpdates.idle(model))
        model.codexJobs.insert("运行中的咨询")
        XCTAssertFalse(BroUpdates.idle(model))
        model.codexJobs.removeAll()
        model.team.pending = [.init(id: "邀请", name: "新同事", code: "111111")]
        XCTAssertFalse(BroUpdates.idle(model))
        model.team.pending.removeAll()
        model.panel = .settings
        XCTAssertFalse(BroUpdates.idle(model))
        model.panel = nil
        model.errorMessage = "工作区尚未保存"
        XCTAssertFalse(BroUpdates.idle(model))
        model.errorMessage = nil
        model.bro.migrating = true
        XCTAssertFalse(BroUpdates.idle(model))
        model.bro.migrating = false
        model.bro.network.issue = "无法保存联系人或项目"
        XCTAssertFalse(BroUpdates.idle(model))
        model.bro.network.issue = ""
        XCTAssertTrue(BroUpdates.idle(model))
        model.updates.start(model: model)
        XCTAssertFalse(model.updates.supported)
        XCTAssertThrowsError(try model.updates.manage(["kind": "install"]))
        XCTAssertThrowsError(try model.updates.manage(["kind": "check", "url": "https://example.invalid"]))
        let second = try WorkspaceModel(root: root, demo: false)
        XCTAssertEqual(second.draft, "保留草稿")
    }
}
