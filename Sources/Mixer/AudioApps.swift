import AppKit
import CoreAudio

/// An app as the mixer sees it: every audio process object that belongs to one
/// .app bundle (browsers and Electron apps play from helper processes).
struct AudioApp {
    let key: String
    let name: String
    let iconPath: String?
    var objects: [AudioObjectID]
    var isPlaying: Bool
}

enum AudioApps {
    private static let ownPID = getpid()

    /// Current audio process objects grouped by app, playing ones first.
    static func scan() -> [AudioApp] {
        var byKey: [String: AudioApp] = [:]
        var order: [String] = []
        var seen: [pid_t: Identity] = [:]
        for object in HAL.objects(HAL.system, kAudioHardwarePropertyProcessObjectList) {
            let pid: pid_t = HAL.value(object, kAudioProcessPropertyPID, -1)
            guard pid > 0, pid != ownPID else { continue }
            let playing = HAL.value(object, kAudioProcessPropertyIsRunningOutput, UInt32(0)) != 0
            let identity = cache[pid] ?? resolve(pid: pid, bundleID: HAL.string(object, kAudioProcessPropertyBundleID))
            seen[pid] = identity
            if byKey[identity.key] == nil {
                byKey[identity.key] = AudioApp(key: identity.key, name: identity.name, iconPath: identity.iconPath,
                                               objects: [], isPlaying: false)
                order.append(identity.key)
            }
            byKey[identity.key]!.objects.append(object)
            if playing { byKey[identity.key]!.isPlaying = true }
        }
        cache = seen  // drop exited pids so a reused pid is resolved afresh
        return order.compactMap { byKey[$0] }
    }

    static func isPlaying(_ objects: [AudioObjectID]) -> Bool {
        objects.contains { HAL.value($0, kAudioProcessPropertyIsRunningOutput, UInt32(0)) != 0 }
    }

    private struct Identity { let key, name: String; let iconPath: String? }

    private static var cache: [pid_t: Identity] = [:]

    private static func resolve(pid: pid_t, bundleID: String?) -> Identity {
        let bundleID = bundleID?.isEmpty == false ? bundleID : nil
        // Safari and other WebKit apps play media from a shared system GPU process.
        if let bundleID, bundleID.hasPrefix("com.apple.WebKit") {
            return Identity(key: "com.apple.WebKit", name: "Safari & WebKit",
                            iconPath: "/Applications/Safari.app")
        }
        var buffer = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        let path = proc_pidpath(pid, &buffer, UInt32(buffer.count)) > 0 ? String(cString: buffer) : ""
        // The outermost .app owns any nested helper apps.
        if let range = path.range(of: ".app/") {
            let appPath = String(path[..<range.lowerBound]) + ".app"
            let name = (appPath as NSString).lastPathComponent.replacingOccurrences(of: ".app", with: "")
            return Identity(key: appPath, name: Bundle(path: appPath)?.displayName ?? name, iconPath: appPath)
        }
        let name = path.isEmpty ? (bundleID ?? "pid \(pid)") : (path as NSString).lastPathComponent
        return Identity(key: bundleID ?? (path.isEmpty ? "pid \(pid)" : path), name: name, iconPath: path.isEmpty ? nil : path)
    }
}

private extension Bundle {
    var displayName: String? {
        (localizedInfoDictionary?["CFBundleDisplayName"] ?? infoDictionary?["CFBundleDisplayName"]
            ?? infoDictionary?["CFBundleName"]) as? String
    }
}
