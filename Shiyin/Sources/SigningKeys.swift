import Foundation
import CryptoKit
import Security

/// Only the public key identifies a signer. Names and abbreviated fingerprints
/// are local display hints. They never form part of a signed document.
struct SigningProfile: Identifiable, Hashable, Sendable {
    let publicKey: Data
    let name: String
    var id: Data { publicKey }
    var fingerprint: String { publicKey.sha256.hex }
    var shortID: String { String(fingerprint.prefix(8)).uppercased() }
    static let firstName = "我的签名"
    static let nameLimit = 16
    static func displayName(_ raw: String, among profiles: [Self], except: Data? = nil) throws -> String {
        let name = raw.cleaned.precomposedStringWithCanonicalMapping
        guard !name.isEmpty else { throw VowError.invalid("给这把密钥起个名字，方便以后选择。") }
        guard name.count <= nameLimit, name.utf8.count <= 160 else {
            throw VowError.invalid("密钥名称最多写 16 个字。")
        }
        let visible = name.unicodeScalars.contains {
            !CharacterSet.whitespacesAndNewlines.contains($0) && !$0.properties.isDefaultIgnorableCodePoint
        }
        guard visible, !name.unicodeScalars.contains(where: { c in
            switch c.value {
            case 0...31, 127...159, 0x061c, 0x200b, 0x200e...0x200f, 0x2028...0x202e, 0x2066...0x2069, 0xfeff: return true
            default: return false
            }
        }) else { throw VowError.invalid("请用一行看得见的文字给密钥命名。") }
        guard !profiles.contains(where: {
            $0.publicKey != except && $0.name.compare(name,options:[.caseInsensitive,.widthInsensitive]) == .orderedSame
        }) else { throw VowError.invalid("已经有一把同名密钥，换个名字就能分清了。") }
        return name
    }
}

enum SigningPlan: Equatable, Sendable {
    case first
    case use(SigningProfile)
    var name: String {
        switch self {case .first: return SigningProfile.firstName; case let .use(profile): return profile.name}
    }
    var publicKey: Data? {
        if case let .use(profile) = self { return profile.publicKey }
        return nil
    }
}

struct KeyDirectory: Sendable {
    let profiles: [SigningProfile]
    let preferred: Data?
    func profile(for key: Data) -> SigningProfile? { profiles.first { $0.publicKey == key } }
    // Do not silently substitute a new default for a key chosen in a draft.
    func plan(selected: Data?) -> SigningPlan? {
        if let key = selected ?? preferred { return profile(for:key).map(SigningPlan.use) }
        return profiles.isEmpty ? .first : nil
    }
    var suggestion: String {
        if profiles.isEmpty { return SigningProfile.firstName }
        var n = profiles.count + 1
        while profiles.contains(where: { $0.name == "密钥 \(n)" }) { n += 1 }
        return "密钥 \(n)"
    }
}

struct Draft: Codable, Equatable, Sendable {
    var text = ""
    var by = ""
    var signingPublicKey: Data?
    // Absent on drafts saved before editable titles were introduced.
    var title: String?
    var effectiveTitle: String { SignedVow.effectiveTitle(title ?? "") }
}

struct KeyInfo: Sendable {
    let account: String
    let label: String?
    let created: Date
}

protocol KeyStorage {
    func entries() throws -> [KeyInfo]
    func read(_ account: String) throws -> Curve25519.Signing.PrivateKey
    func insert(_ account: String, name: String, key: Curve25519.Signing.PrivateKey) throws
    func rename(_ account: String, name: String) throws
    func preferredKey() throws -> Data?
    func setPreferredKey(_ publicKey: Data) throws
}

/// Preserve the service and the original ed25519-v1 item in place. Each new
/// secret is its own protected item, addressed by its complete public key.
/// No enumeration of private values and no deletion or replacement of keys.
private struct DeviceKeyStorage: KeyStorage, Sendable {
    private let service = (Bundle.main.bundleIdentifier ?? "Shiyin") + ".signing"
    private let unavailable = VowError.invalid("暂时无法读取密钥。请解锁设备后再试。")
    private let saveError = VowError.invalid("密钥还没保存好，请解锁设备后再试。")
    private func query(_ account:String? = nil, preference:Bool = false) -> [String:Any] {
        var result: [String:Any] = [
            kSecClass as String:kSecClassGenericPassword,
            kSecAttrService as String:preference ? service + ".preference" : service,
            kSecAttrSynchronizable as String:false
        ]
        if let account { result[kSecAttrAccount as String] = account }
        return result
    }
    private func protected(_ item:[String:Any], data:Data) -> [String:Any] {
        var copy = item
        copy[kSecValueData as String] = data
        #if !targetEnvironment(macCatalyst)
        copy[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        #endif
        return copy
    }
    func entries() throws -> [KeyInfo] {
        var q = query()
        q[kSecReturnAttributes as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitAll
        var value:CFTypeRef?
        let status = SecItemCopyMatching(q as CFDictionary,&value)
        if status == errSecItemNotFound { return [] }
        guard status == errSecSuccess, let rows = value as? [[String:Any]] else { throw unavailable }
        return try rows.map { row in
            guard let account = row[kSecAttrAccount as String] as? String else { throw unavailable }
            return KeyInfo(account:account,label:row[kSecAttrLabel as String] as? String,
                           created:row[kSecAttrCreationDate as String] as? Date ?? .distantPast)
        }
    }
    private func data(_ account:String, preference:Bool=false) throws -> Data? {
        var q = query(account,preference:preference)
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var value:CFTypeRef?
        let status = SecItemCopyMatching(q as CFDictionary,&value)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = value as? Data else { throw unavailable }
        return data
    }
    func read(_ account:String) throws -> Curve25519.Signing.PrivateKey {
        guard let raw = try data(account) else { throw VowError.noKey }
        guard let key = try? Curve25519.Signing.PrivateKey(rawRepresentation:raw) else { throw unavailable }
        return key
    }
    func insert(_ account:String,name:String,key:Curve25519.Signing.PrivateKey) throws {
        var item = protected(query(account),data:key.rawRepresentation)
        item[kSecAttrLabel as String] = name
        guard SecItemAdd(item as CFDictionary,nil) == errSecSuccess else { throw saveError }
    }
    func rename(_ account:String,name:String) throws {
        let update = [kSecAttrLabel as String:name]
        guard SecItemUpdate(query(account) as CFDictionary, update as CFDictionary) == errSecSuccess else {
            throw VowError.invalid("名称没有改动，请解锁设备后再试。")
        }
    }
    func preferredKey() throws -> Data? { try data("default",preference:true) }
    func setPreferredKey(_ publicKey:Data) throws {
        let q = query("default",preference:true)
        let attributes = [kSecValueData as String:publicKey]
        var status = SecItemUpdate(q as CFDictionary,attributes as CFDictionary)
        if status == errSecItemNotFound {
            status = SecItemAdd(protected(q,data:publicKey) as CFDictionary,nil)
        }
        guard status == errSecSuccess else { throw VowError.invalid("还没设为默认密钥，请稍后再试。") }
    }
}

struct SigningKeys {
    typealias Secret = Curve25519.Signing.PrivateKey
    static let device = SigningKeys(storage:DeviceKeyStorage())
    let storage: any KeyStorage
    static let legacy = "ed25519-v1"
    static let prefix = "ed25519-v2."
    private let changed = VowError.invalid("签名密钥有变化。草稿还在，请重新选一把密钥。")
    private func account(_ bytes: Data) -> String { Self.prefix + bytes.hex }

    func directory() throws -> KeyDirectory {
        let entries = try storage.entries().sorted {
            if ($0.account == Self.legacy) != ($1.account == Self.legacy) { return $0.account == Self.legacy }
            return $0.created == $1.created ? $0.account < $1.account : $0.created < $1.created
        }
        var profiles = [SigningProfile]()
        for entry in entries {
            let publicKey: Data
            if entry.account == Self.legacy {
                publicKey = try storage.read(entry.account).publicKey.rawRepresentation
            } else if entry.account.hasPrefix(Self.prefix) {
                let raw = String(entry.account.dropFirst(Self.prefix.count))
                guard raw.utf8.count == 64, let key = try? Data(hex:raw), key.count == 32 else { throw changed }
                publicKey = key
            } else { continue }
            guard !profiles.contains(where:{$0.publicKey==publicKey}) else {throw changed}
            let label = entry.label?.cleaned ?? ""
            let name = label.isEmpty ? SigningProfile.firstName : label
            profiles.append(SigningProfile(publicKey:publicKey,name:name))
        }
        let preferred = try storage.preferredKey() ?? profiles.first?.publicKey
        if let preferred, let i = profiles.firstIndex(where:{$0.publicKey==preferred}), i>0 {
            let first = profiles.remove(at:i)
            profiles.insert(first,at:0)
        }
        return KeyDirectory(profiles:profiles,preferred:preferred)
    }
    // This is the only path from a document's public key to a private key.
    // Never select by alias, fingerprint prefix, imported flags, or preference.
    private func resolve(_ publicKey:Data) throws -> (account:String,key:Secret) {
        guard publicKey.count == 32 else { throw VowError.noKey }
        var id = account(publicKey)
        let key:Secret
        do { key = try storage.read(id) }
        catch VowError.noKey {
            id = Self.legacy
            key = try storage.read(id)
        }
        guard key.publicKey.rawRepresentation == publicKey else { throw VowError.noKey }
        return (id,key)
    }
    func matching(_ publicKey: Data) throws -> Secret { try resolve(publicKey).key }
    func hasKey(_ publicKey: Data) -> Bool { (try? matching(publicKey)) != nil }
    func create(name:String) throws -> SigningProfile {
        let before = try directory()
        let name = try SigningProfile.displayName(name,among:before.profiles)
        // Preserve the implicit first key even if two creation dates tie.
        // Write the public preference before adding a second item.
        if let first=before.preferred, before.profile(for:first) != nil,
           try storage.preferredKey()==nil { try storage.setPreferredKey(first) }
        let key = Secret()
        let publicKey = key.publicKey.rawRepresentation
        try storage.insert(account(publicKey),name:name,key:key)
        try SignatureIdentity.checkDevice(matching(publicKey),expected:publicKey)
        return SigningProfile(publicKey:publicKey,name:name)
    }
    func rename(_ profile:SigningProfile,to name:String) throws {
        let name = try SigningProfile.displayName(name,among:directory().profiles,except:profile.publicKey)
        try storage.rename(resolve(profile.publicKey).account,name:name)
    }
    func setDefault(_ profile:SigningProfile) throws {
        _ = try matching(profile.publicKey)
        try storage.setPreferredKey(profile.publicKey)
    }
    func sign(_ draft:Draft,confirmed plan:SigningPlan,visibility:Visibility) throws -> SignedVow {
        try SignedVow.validateNew(draft.text.cleaned,by:draft.by.cleaned,title:draft.effectiveTitle)
        let current = try directory()
        guard current.plan(selected:draft.signingPublicKey) == plan else { throw changed }
        let profile: SigningProfile
        switch plan {
        case .first: profile = try create(name:plan.name)
        case let .use(chosen): profile = chosen
        }
        let key = try matching(profile.publicKey)
        return try SignedVow.sign(text:draft.text,by:draft.by,title:draft.effectiveTitle,visibility:visibility,using:key)
    }
    /// A new, document-bound challenge on every tap. Nothing supplied in
    /// the file can claim possession, and no message is sent to a server.
    func claim(_ vow:SignedVow) throws {
        let challenge = try SignerCheck(vow)
        let reply = try SignerCheck.answer(vow,request:challenge.request,with:matching(vow.key))
        try challenge.check(reply)
    }
}

/// Serialize user-initiated key operations away from the main actor. Only public
/// profiles, signed documents and replies cross back into the interface.
actor SigningService {
    static let shared = SigningService()
    private let keys = SigningKeys.device
    func load() throws -> KeyDirectory { try keys.directory() }
    func create(_ name:String) throws -> SigningProfile { try keys.create(name:name) }
    func rename(_ key:SigningProfile,to name:String) throws { try keys.rename(key,to:name) }
    func prefer(_ key:SigningProfile) throws { try keys.setDefault(key) }
    func test(_ key:SigningProfile) throws {
        try SignatureIdentity.checkDevice(keys.matching(key.publicKey),expected:key.publicKey)
    }
    func sign(_ draft:Draft,plan:SigningPlan,visibility:Visibility) throws -> SignedVow {
        try keys.sign(draft,confirmed:plan,visibility:visibility)
    }
    func claim(_ vow:SignedVow) throws { try keys.claim(vow) }
    func reply(_ vow:SignedVow,to request:String) throws -> String {
        try SignerCheck.answer(vow,request:request,with:keys.matching(vow.key))
    }
}
