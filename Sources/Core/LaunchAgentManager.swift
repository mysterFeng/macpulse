import Foundation

final class LaunchAgentManager {
    static let label = "local.macpulse.app"

    private let plistURL: URL

    init(plistURL: URL? = nil) {
        if let custom = plistURL {
            self.plistURL = custom
        } else {
            let home = FileManager.default.homeDirectoryForCurrentUser
            self.plistURL = home
                .appendingPathComponent("Library")
                .appendingPathComponent("LaunchAgents")
                .appendingPathComponent("\(Self.label).plist")
        }
    }

    var isEnabled: Bool {
        FileManager.default.fileExists(atPath: plistURL.path)
    }

    func setEnabled(_ enabled: Bool, executablePath: String? = Bundle.main.executablePath) throws {
        if enabled {
            guard let execPath = executablePath, !execPath.isEmpty else {
                throw NSError(
                    domain: "MacPulse.LaunchAgent",
                    code: 1,
                    userInfo: [NSLocalizedDescriptionKey: "无法确定可执行文件路径"]
                )
            }
            let dir = plistURL.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

            let plist: [String: Any] = [
                "Label": Self.label,
                "ProgramArguments": [execPath],
                "RunAtLoad": true,
                "KeepAlive": false,
                "ProcessType": "Interactive",
            ]
            let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
            try data.write(to: plistURL, options: .atomic)
        } else {
            if FileManager.default.fileExists(atPath: plistURL.path) {
                try FileManager.default.removeItem(at: plistURL)
            }
        }
    }
}
