import Foundation
import MatrixRustSDK
import OSLog
import Utils

/// MATRIX-324: the account of a saved session that the server ended with a
/// soft logout. The server kept its device, and the device keeps its store
/// and keys on this Mac or iPhone. "Sign In Again" signs in on that device.
public struct SoftLogoutAccount: Equatable, Sendable {
    public let userID: String
    public let homeserverURL: String
    public let deviceID: String
    let storeID: String

    init(_ session: UserSession) {
        userID = session.userID
        homeserverURL = session.homeserverURL
        deviceID = session.deviceID
        storeID = session.storeID
    }

    /// For a preview or a snapshot.
    public init(userID: String, homeserverURL: String, deviceID: String) {
        self.userID = userID
        self.homeserverURL = homeserverURL
        self.deviceID = deviceID
        storeID = ""
    }

    /// The user name that the sign-in sends: the full user ID of the
    /// account, if `username` names it.
    ///
    /// It asks the server nothing. A full user ID must be this one. A user
    /// name with no server is the local part, and the server of this
    /// account. Matrix user IDs are lower case, and the server makes a user
    /// name lower case at a sign-in, so the comparison ignores the case.
    ///
    /// - Throws: `SignInAgainError.otherAccount` for another account.
    func loginUsername(for username: String) throws -> String {
        let typed = username.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let saved = userID.lowercased()
        if typed.hasPrefix("@") {
            guard typed == saved else { throw SignInAgainError.otherAccount(userID: userID) }
        } else {
            guard !typed.isEmpty, typed == Self.localpart(of: saved) else {
                throw SignInAgainError.otherAccount(userID: userID)
            }
        }
        return userID
    }

    /// The part of a user ID between "@" and the first ":".
    private static func localpart(of userID: String) -> Substring {
        userID.dropFirst().prefix { $0 != ":" }
    }
}

/// MATRIX-324: what the saved session lets a launch do. One keychain read
/// (`MatrixClient.savedSessionState`).
public enum SavedSessionState: Equatable, Sendable {
    /// No saved session: the sign-in shows.
    case none
    /// A session to restore, or a keychain that could not be read.
    case saved
    /// A session that the server ended with a soft logout: "Sign In Again"
    /// shows, and nothing is restored.
    case softLoggedOut(SoftLogoutAccount)
}

/// MATRIX-324: the result of the restore at launch, from its one keychain
/// read (`MatrixClient.restoreSavedSession`).
public enum SessionRestore {
    /// The restored session.
    case restored(MatrixClient)
    /// No saved session: the sign-in shows.
    case none
    /// A session that the server ended with a soft logout: "Sign In Again"
    /// shows, and nothing is restored.
    case softLoggedOut(SoftLogoutAccount)

    /// The result of a restore that gives a client or nil.
    public init(_ client: MatrixClient?) {
        self = client.map { .restored($0) } ?? .none
    }
}

/// MATRIX-324: why a sign-in again did not start or did not end.
public enum SignInAgainError: LocalizedError, Equatable {
    /// The user name is of another account. The sign-in sent no request.
    case otherAccount(userID: String)
    /// The saved session is not the one of the screen any more: a sign-in or
    /// a Sign Out replaced or removed it.
    case sessionChanged
    /// A sign-in again or a Sign Out runs now.
    case busy
    /// The store of the device is not on this device. A sign-in with the
    /// saved device ID would make new keys for the device on the server.
    case storeMissing
    /// The SDK client of the session that ended is still open. A second
    /// client on its store could damage the keys.
    case oldSessionOpen

    public var errorDescription: String? {
        switch self {
        case let .otherAccount(userID):
            "This device is signed in as \(userID). To use another account, choose Sign Out."
        case .sessionChanged:
            "The saved session changed. Choose Sign Out, then sign in."
        case .busy:
            "A sign-in runs now."
        case .oldSessionOpen:
            "The old session is still open in Round. Quit Round, open it again, then sign in."
        case .storeMissing:
            "The encryption keys of this session are not on this device. Choose Sign Out, then sign in."
        }
    }

    /// The text to show for an error of the sign-in again.
    public static func message(for error: Error) -> String {
        switch error {
        case let error as SignInAgainError:
            return error.errorDescription ?? String(describing: error)
        case let ClientError.MatrixApi(_, code, msg, _):
            // The server's answer to a wrong password.
            return code == "M_FORBIDDEN" ? "The password is not correct. Try again." : msg
        case let ClientError.Generic(msg, _):
            return msg
        default:
            return error.localizedDescription
        }
    }
}

/// MATRIX-324: the parts of a sign-in again that touch the keychain, the
/// store folders, and the SDK. A test replaces them.
struct KeptDeviceSessions {
    /// The saved session, with its store passphrase.
    var loadSaved: @MainActor () throws -> UserSession?
    /// Whether the data folder of a store exists.
    var storeExists: @MainActor (_ storeID: String) -> Bool
    /// A client with no session, on the store of `session`, with its known
    /// homeserver URL.
    var buildClient: @MainActor (_ session: UserSession) async throws -> ClientProtocol
    /// Saves the session of the new client over the saved session, if that
    /// is of the same store (MATRIX-309). Returns whether it saved.
    var save: @MainActor (MatrixClient) throws -> Bool
    /// Removes the store folders and the saved session of `account`.
    var remove: @MainActor (_ account: SoftLogoutAccount) throws -> Void

    static var live: KeptDeviceSessions {
        KeptDeviceSessions(
            loadSaved: { try MatrixClient.savedItem() },
            storeExists: { storeID in
                FileManager.default.fileExists(atPath: URL.sessionData(for: storeID).path(percentEncoded: false))
            },
            buildClient: { session in
                // The builder of the restore, with the store, its passphrase, and
                // the known homeserver URL. `build()` makes no request. The
                // session delegate is the one of a sign-in client.
                try await MatrixClient.clientBuilder(
                    homeserver: .known(url: session.homeserverURL),
                    storeId: session.storeID,
                    storePassphrase: session.storePassphrase
                )
                .setSessionDelegate(
                    sessionDelegate: MatrixClientSessionDelegate(storeID: session.storeID, storePassphrase: session.storePassphrase)
                )
                .build()
            },
            save: { client in
                try client.keychainGate.save(client.userSession())
            },
            remove: { account in
                // The item first: a marked item with no store must not stay.
                // MATRIX-309: not the session of another store.
                if try MatrixClient.savedItem()?.storeID == account.storeID {
                    try AppKeychain().removeAll()
                }
                MatrixClient.removeStoreFolders(of: account.storeID)
            }
        )
    }
}

extension MatrixClient {
    /// MATRIX-324: removes the data and cache folders of a store. It
    /// refuses an ID that is empty or that is not one path component, so it
    /// never removes a store root or a folder outside it.
    ///
    /// - Returns: Whether the ID was accepted.
    @discardableResult
    static func removeStoreFolders(of storeID: String) -> Bool {
        guard isStoreFolderName(storeID) else {
            Logger.matrixClient.error("refused to remove the store folders of an ID that is not a folder name")
            return false
        }
        try? FileManager.default.removeItem(at: .sessionData(for: storeID))
        try? FileManager.default.removeItem(at: .sessionCaches(for: storeID))
        return true
    }

    /// Whether `storeID` names one folder in a store root.
    static func isStoreFolderName(_ storeID: String) -> Bool {
        !storeID.isEmpty && storeID != "." && storeID != ".." && !storeID.contains("/") && !storeID.contains("\\")
            && !storeID.contains("\0")
    }
}
