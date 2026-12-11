import AppKit
import CoreAudio

// Browsers and Electron apps play from helper processes, so an app groups every audio process
// object of one .app bundle.
struct AudioApp {
    let key: String
    let name: String
    let iconPath: String?
    var objects: [AudioObjectID]
    var isPlaying: Bool
}

enum AudioApps {
    private static let ownPID = getpid()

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
        // Dropping exited pids makes a reused pid resolve afresh.
        cache = seen
        return order.compactMap { byKey[$0] }
    }

    static func isPlaying(_ objects: [AudioObjectID]) -> Bool {
        objects.contains { HAL.value($0, kAudioProcessPropertyIsRunningOutput, UInt32(0)) != 0 }
    }

    private struct Identity {
        let key: String
        let name: String
        let iconPath: String?
    }

    private static var cache: [pid_t: Identity] = [:]

    private static func resolve(pid: pid_t, bundleID: String?) -> Identity {
        let bundleID = bundleID?.isEmpty == false ? bundleID : nil
        // Safari and other WebKit apps play media from a shared system GPU process.
        if let bundleID, bundleID.hasPrefix("com.apple.WebKit") {
            return Identity(key: "com.apple.WebKit", name: "Safari & WebKit",
                            iconPath: "/Applications/Safari.app")
        }
        let path = executablePath(pid: pid)
        // The outermost .app owns any nested helper apps.
        if let range = path.range(of: ".app/") {
            let appPath = String(path[..<range.lowerBound]) + ".app"
            let name = (appPath as NSString).lastPathComponent.replacingOccurrences(of: ".app", with: "")
            return Identity(key: appPath, name: Bundle(path: appPath)?.displayName ?? name, iconPath: appPath)
        }
        guard !path.isEmpty else {
            return Identity(key: bundleID ?? "pid \(pid)", name: bundleID ?? "pid \(pid)", iconPath: nil)
        }
        return Identity(key: bundleID ?? path, name: (path as NSString).lastPathComponent, iconPath: path)
    }

    private static func executablePath(pid: pid_t) -> String {
        var buffer = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        return proc_pidpath(pid, &buffer, UInt32(buffer.count)) > 0 ? String(cString: buffer) : ""
    }
}

private extension Bundle {
    var displayName: String? {
        (localizedInfoDictionary?["CFBundleDisplayName"] ?? infoDictionary?["CFBundleDisplayName"]
            ?? infoDictionary?["CFBundleName"]) as? String
    }
}
