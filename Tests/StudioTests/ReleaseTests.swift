import Foundation
import Testing

@testable import MusicStudio

struct ReleaseTests {
    private static func requireUpdate(_ value: Bool) throws {
        guard value else { throw UpdateProblem.rejected }
    }
    @Test static func verifyUpdate() throws {
        let disk = "https://github.com/kyuob/VoiceWeave/releases/download/v1.10.1/VoiceWeave-1.10.1-arm64.dmg"
        func response(_ tag: String, state: String = "uploaded", draft: Bool = false,
                      preview: Bool = false, url: String? = nil) throws -> ReleaseStatus {
            let asset: [String: Any] = ["name": ReleaseStatus.product + "-1.10.1-arm64.dmg",
                                       "state": state, "size": 100, "browser_download_url": url ?? disk]
            let json = try JSONSerialization.data(withJSONObject: [
                "tag_name": tag, "draft": draft, "prerelease": preview, "assets": [asset]
            ])
            return ReleaseStatus.parse(json, installed: "1.9.12")
        }
        try requireUpdate(ReleaseStatus.disk("v1.10.1")?.absoluteString == disk)
        try requireUpdate(ReleaseStatus.archive("v1.10.1")?.absoluteString == String(disk.dropLast(3)) + "zip")
        try requireUpdate(try response("v1.10.1") == .newer("v1.10.1", hasDisk: true))
        try requireUpdate(try response("v1.10.1", url: "https://example.invalid/") == .newer("v1.10.1"))
        try requireUpdate(try response("v1.10.1", state: "open") == .newer("v1.10.1"))
        try requireUpdate(try response("v1.10.1", preview: true) == .unavailable)
        try requireUpdate(try response("v1.10.1", draft: true) == .unavailable)
        try requireUpdate(try response("v1.9.12") == .current)
        try requireUpdate(try response("v1.8.99") == .current)
        for tag in ["v01.10.1", "v1.10.1\n", "v1.10.1-beta", "v1.2", "v1.2.3/other", "10.0.0", "v9999999.1.1"] {
            try requireUpdate(try response(tag) == .unavailable)
        }
        try requireUpdate(ReleaseStatus.parse(Data(), installed: "1.0.0") == .unavailable)
        let bytes = Data("abc".utf8)
        try Release.validate(bytes, digest: "sha256:ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
        try requireUpdate((try? Release.validate(bytes, digest: "sha256:wrong")) == nil)
        print("PASS update metadata, stable versions, official DMG, ZIP URL and digest")
    }
}
