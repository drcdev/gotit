import Foundation
import Testing
@testable import GotIt

struct TaskManagerSettingsTests {
    private let defaults: UserDefaults
    private let suite = "dev.drc.gotit.tests.\(UUID().uuidString)"
    private let secrets = TemporarySecretStore()

    init() {
        defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
    }

    private func connection(_ address: String = "https://tasks.example.com/mcp") -> TaskManagerConnection {
        TaskManagerConnection(kind: .mindwtr, address: try! ServerAddress(address), serverName: "mindwtr-mcp 1.1.17")
    }

    @Test func remembersTheTaskManagerAndKeepsTheTokenApart() throws {
        let settings = TaskManagerSettings(defaults: defaults, secrets: secrets)
        #expect(settings.connection == nil)
        try settings.connect(connection(), token: "  secret-token-0123456789\n")

        // The next time the app runs.
        let later = TaskManagerSettings(defaults: defaults, secrets: secrets)
        #expect(later.connection?.name == "Mindwtr")
        #expect(later.connection?.address.host == "tasks.example.com")
        #expect(later.connection?.usesToken == true)
        #expect(try later.token() == "secret-token-0123456789")

        // The token is nowhere in what is saved with the settings.
        let saved = defaults.dictionaryRepresentation().description + (defaults.data(forKey: "taskManager.connection").map { String(decoding: $0, as: UTF8.self) } ?? "")
        #expect(saved.contains("tasks.example.com"))
        #expect(!saved.contains("secret-token"))
        defaults.removePersistentDomain(forName: suite)
    }

    @Test func aTokenIsOnlyEverFoundForTheAddressItWasEnteredFor() throws {
        let settings = TaskManagerSettings(defaults: defaults, secrets: secrets)
        try settings.connect(connection(), token: "secret-token")

        // As if the saved address had been changed behind the app's back, to send the token somewhere else.
        var moved = connection("https://evil.example.com/mcp")
        moved.usesToken = true
        defaults.set(try JSONEncoder().encode(moved), forKey: "taskManager.connection")
        let tampered = TaskManagerSettings(defaults: defaults, secrets: secrets)
        #expect(tampered.connection?.address.host == "evil.example.com")
        #expect(throws: SecretStoreError.self) { try tampered.token() }
        defaults.removePersistentDomain(forName: suite)
    }

    @Test func connectingSomewhereElseForgetsTheOldToken() throws {
        let settings = TaskManagerSettings(defaults: defaults, secrets: secrets)
        try settings.connect(connection(), token: "first-token")
        try settings.connect(connection("https://other.example.com/mcp"), token: "second-token")
        #expect(try settings.token() == "second-token")
        #expect(try secrets.secret(named: "https://tasks.example.com") == nil)
        defaults.removePersistentDomain(forName: suite)
    }

    @Test func disconnectingForgetsTheAddressAndTheToken() throws {
        let settings = TaskManagerSettings(defaults: defaults, secrets: secrets)
        try settings.connect(connection(), token: "secret-token")
        try settings.disconnect()
        #expect(settings.connection == nil)
        #expect(try settings.token() == nil)
        #expect(try secrets.secret(named: "https://tasks.example.com") == nil)
        #expect(TaskManagerSettings(defaults: defaults, secrets: secrets).connection == nil)
    }

    @Test func aServerThatAsksForNoTokenKeepsNone() throws {
        let settings = TaskManagerSettings(defaults: defaults, secrets: secrets)
        try settings.connect(connection(), token: "   ")
        #expect(settings.connection?.usesToken == false)
        #expect(try settings.token() == nil)
        defaults.removePersistentDomain(forName: suite)
    }

    @Test func choicesAreKept() throws {
        let settings = TaskManagerSettings(defaults: defaults, secrets: secrets)
        try settings.connect(connection(), token: "secret-token")
        #expect(settings.connection?.sendsWhenReviewed == true)
        #expect(settings.connection?.includesQuote == true)
        settings.setSendsWhenReviewed(false)
        settings.setIncludesQuote(false)
        let later = TaskManagerSettings(defaults: defaults, secrets: secrets)
        #expect(later.connection?.sendsWhenReviewed == false)
        #expect(later.connection?.includesQuote == false)
        defaults.removePersistentDomain(forName: suite)
    }

    @Test func aLockedKeychainIsToldApartFromAMissingToken() throws {
        let settings = TaskManagerSettings(defaults: defaults, secrets: secrets)
        try settings.connect(connection(), token: "secret-token")
        secrets.isLocked.withLock { $0 = true }
        #expect(throws: SecretStoreError.locked) { try settings.token() }
        defaults.removePersistentDomain(forName: suite)
    }

    @Test func aSavedAddressThatIsNotEncryptedIsNotUsed() {
        defaults.set(Data(#"{"kind":"mindwtr","address":"http://tasks.example.com/mcp","usesToken":true,"sendsWhenReviewed":true,"includesQuote":true}"#.utf8), forKey: "taskManager.connection")
        #expect(TaskManagerSettings(defaults: defaults, secrets: secrets).connection == nil)
        defaults.removePersistentDomain(forName: suite)
    }

    @Test func eachKindOfTaskManagerHasItsWayOfTakingATask() {
        #expect(connection().profile is MindwtrProfile)
        var other = TaskManagerConnection(kind: .other, address: try! ServerAddress("https://issues.example.com/mcp"))
        #expect(other.profile == nil)
        #expect(other.name == "issues.example.com")
        other.mapping = ToolMapping(tool: "create_issue", title: "title")
        #expect(other.profile is MappedToolProfile)
    }
}

/// The real keychain, as the Simulator and a device have it. Filed apart from the app's own tokens.
struct KeychainSecretStoreTests {
    private let store = KeychainSecretStore(service: "dev.drc.gotit.tests.\(UUID().uuidString)")

    @Test func keepsReplacesAndForgetsASecret() throws {
        let name = "https://tasks.example.com"
        #expect(try store.secret(named: name) == nil)
        try store.keep("first-token", named: name)
        #expect(try store.secret(named: name) == "first-token")
        try store.keep("second-token ü", named: name)
        #expect(try store.secret(named: name) == "second-token ü")
        #expect(try store.secret(named: "https://other.example.com") == nil)
        try store.forget(named: name)
        #expect(try store.secret(named: name) == nil)
        // Forgetting what is not there is not an error.
        try store.forget(named: name)
    }

    /// Read back from the keychain itself: only while unlocked, only on this device, never synchronised.
    @Test func theTokenIsHeldToThisDeviceAndToWhileItIsUnlocked() throws {
        let name = "https://tasks.example.com"
        try store.keep("secret-token", named: name)
        defer { try? store.forget(named: name) }
        let query: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword, kSecAttrService: store.service, kSecAttrAccount: name,
            kSecReturnAttributes: true, kSecAttrSynchronizable: kSecAttrSynchronizableAny,
        ]
        var found: CFTypeRef?
        #expect(SecItemCopyMatching(query as CFDictionary, &found) == errSecSuccess)
        let attributes = try #require(found as? [CFString: Any])
        #expect(attributes[kSecAttrAccessible] as? String == kSecAttrAccessibleWhenUnlockedThisDeviceOnly as String)
        #expect((attributes[kSecAttrSynchronizable] as? Bool ?? false) == false)
    }
}
