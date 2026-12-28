import Foundation
import NetFS
import Security
import LocalAuthentication

enum ShareError: Error, Equatable {
    case notConfigured, needsPassword, keychain(OSStatus), connection(Int32), unavailable, notDirectory
}

/// Connection details stay outside the source tree and the application bundle.
/// The password is kept separately in the user's login Keychain.
struct ShareSettings: Decodable {
    let host: String
    let user: String
    let volume: String
    let folder: String

    static let file = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("local.myalbums.frame/Share.json")

    static func load(from file: URL = Self.file) -> Self? {
        guard let data = try? Data(contentsOf: file),
              let settings = try? JSONDecoder().decode(Self.self, from: data),
              settings.url != nil else { return nil }
        return settings
    }

    var url: URL? {
        let fields = [host, user, volume, folder]
        guard fields.allSatisfy({ !$0.isEmpty && $0 == $0.trimmingCharacters(in: .whitespacesAndNewlines)
            && $0.rangeOfCharacter(from: .controlCharacters) == nil }),
              host.range(of: #"^[A-Za-z0-9][A-Za-z0-9.-]*$"#, options: .regularExpression) != nil,
              [volume, folder].allSatisfy({ $0 != "." && $0 != ".." && !$0.contains("/") && !$0.contains("\\") })
        else { return nil }
        var parts = URLComponents()
        parts.scheme = "smb"
        parts.host = host
        parts.path = "/" + volume
        return parts.url
    }

    // Match the network source, not just the Finder volume name. Two servers
    // may both publish a share with the same name.
    func matches(_ source: String) -> Bool {
        guard let parts = URLComponents(string: "smb:" + source),
              parts.host?.lowercased() == host.lowercased(), parts.port == nil || parts.port == 445,
              parts.path.lowercased() == "/" + volume.lowercased() else { return false }
        return parts.user?.split(separator: ";").last?.lowercased() == user.lowercased()
    }
}

enum Share {
    static let settings = ShareSettings.load()
    static var folder: String { settings?.folder ?? "MyAlbums" }
    static var address: URL? { settings?.url?.appendingPathComponent(folder) }

    static func mountedRoot() -> URL? {
        guard let settings else { return nil }
        var buffer: UnsafeMutablePointer<statfs>?
        let count = getmntinfo_r_np(&buffer, MNT_NOWAIT)
        guard count > 0, let buffer else { return nil }
        defer { free(buffer) }
        for index in 0..<Int(count) {
            var fs = buffer[index]
            let kind = withUnsafeBytes(of: &fs.f_fstypename) { String(cString: $0.baseAddress!.assumingMemoryBound(to: CChar.self)) }
            guard kind == "smbfs" else { continue }
            let source = withUnsafeBytes(of: &fs.f_mntfromname) { String(cString: $0.baseAddress!.assumingMemoryBound(to: CChar.self)) }
            if settings.matches(source) {
                let path = withUnsafeBytes(of: &fs.f_mntonname) { String(cString: $0.baseAddress!.assumingMemoryBound(to: CChar.self)) }
                return URL(fileURLWithPath: path, isDirectory: true)
            }
        }
        return nil
    }

    // Only called on a worker queue. NetAuth must never pop up a dialog
    // when the user has walked away or the home server is offline.
    static func connect() throws -> URL {
        guard let settings, let url = settings.url else { throw ShareError.notConfigured }
        let root: URL
        if let mounted = mountedRoot() {
            root = mounted
        } else {
            let password = try Vault.read()
            let open = NSMutableDictionary(dictionary: [kNAUIOptionKey: kNAUIOptionNoUI])
            let options = NSMutableDictionary(dictionary: [kNetFSSoftMountKey: true])
            let status = NetFSMountURLSync(url as CFURL, nil, settings.user as CFString, password as CFString,
                                            open, options, nil)
            guard status == 0 || status == EEXIST, let mounted = mountedRoot() else {
                throw ShareError.connection(status)
            }
            root = mounted
        }
        let directory = root.appendingPathComponent(folder, isDirectory: true)
        let info = try directory.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        guard info.isDirectory == true, info.isSymbolicLink != true else { throw ShareError.notDirectory }
        return directory
    }
}

// One generic password belonging to this app. Never put the password in
// an SMB URL, defaults, process arguments, logs, or the application bundle.
enum Vault {
    private static func key(for settings: ShareSettings) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "local.myalbums.frame.smb",
            kSecAttrAccount as String: "\(settings.user)@\(settings.host)/\(settings.volume)"
        ]
    }

    static func read() throws -> String {
        guard let settings = Share.settings else { throw ShareError.notConfigured }
        var query = key(for: settings)
        query[kSecReturnData as String] = true
        let context = LAContext()
        context.interactionNotAllowed = true
        query[kSecUseAuthenticationContext as String] = context
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { throw ShareError.needsPassword }
        guard status == errSecSuccess, let data = result as? Data,
              let value = String(data: data, encoding: .utf8), !value.isEmpty else {
            throw ShareError.keychain(status)
        }
        return value
    }

    static func save(_ value: String) throws {
        guard let settings = Share.settings else { throw ShareError.notConfigured }
        guard !value.isEmpty else { throw ShareError.needsPassword }
        let data = Data(value.utf8)
        let key = key(for: settings)
        var fields = key
        fields[kSecAttrLabel as String] = "MyAlbums · SMB (\(settings.host))"
        fields[kSecValueData as String] = data
        var status = SecItemAdd(fields as CFDictionary, nil)
        if status == errSecDuplicateItem {
            status = SecItemUpdate(key as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        }
        guard status == errSecSuccess else { throw ShareError.keychain(status) }
    }
}
