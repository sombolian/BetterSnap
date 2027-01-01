import AppKit
import Security

/// Sends a snip to the user's own S3-compatible storage. Nothing is ever sent
/// without a click on Upload, and the item stays hidden until it is set up.
final class SnipUploader {
    private var isSending = false
    var isConfigured: Bool { UploadAccount.destination != nil }

    func send(_ snip: Snip, done: @escaping (Result<URL, Error>) -> Void) {
        guard !isSending else { done(.failure(UploadIssue("An upload is already running."))); return }
        guard let destination = UploadAccount.destination else {
            done(.failure(UploadIssue("Set up uploads in Settings first.")))
            return
        }
        isSending = true
        let png = snip.png
        let finish: (Result<URL, Error>) -> Void = { result in
            DispatchQueue.main.async { self.isSending = false; done(result) }
        }
        DispatchQueue.global(qos: .userInitiated).async {
            do {
                let urls = try destination.urls(id: UUID())
                let account = try UploadAccount.read(matching: destination)
                guard let data = png.data else { throw UploadIssue("The snip couldn’t be read.") }
                let request = try UploadSigner.request(url: urls.put, data: data, credentials: account)
                let configuration = URLSessionConfiguration.ephemeral
                configuration.urlCredentialStorage = nil
                configuration.httpCookieStorage = nil
                configuration.urlCache = nil
                configuration.timeoutIntervalForRequest = 45
                configuration.timeoutIntervalForResource = 180
                let session = URLSession(configuration: configuration,
                                         delegate: UploadTransfer(link: urls.link, completion: finish), delegateQueue: nil)
                session.uploadTask(with: request, from: data).resume()
                session.finishTasksAndInvalidate()
            } catch { finish(.failure(error)) }
        }
    }
}

/// Never replay the signed request to a redirected host, use system account
/// credentials, or pass a server's response body through to alerts or logs.
private final class UploadTransfer: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    let link: URL
    let completion: (Result<URL, Error>) -> Void

    init(link: URL, completion: @escaping (Result<URL, Error>) -> Void) {
        self.link = link
        self.completion = completion
    }

    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didReceive challenge: URLAuthenticationChallenge,
                    completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        let trust = challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust
        completionHandler(trust ? .performDefaultHandling : .cancelAuthenticationChallenge, nil)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard error == nil, let response = task.response as? HTTPURLResponse else {
            completion(.failure(UploadIssue("The upload didn’t finish. Check your connection.")))
            return
        }
        switch response.statusCode {
        case 200...299:
            completion(.success(link))
        case 300...399:
            completion(.failure(UploadIssue("The server sent the upload elsewhere. Check the region and endpoint.")))
        case 401, 403:
            completion(.failure(UploadIssue("The storage refused the upload. Check the keys and the region.")))
        default:
            completion(.failure(UploadIssue("The upload failed with error \(response.statusCode).")))
        }
    }
}

enum UploadAccount {
    private static let setting = "s3.upload.destination"
    private static var key: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: (Bundle.main.bundleIdentifier ?? "local.bettersnap") + ".s3",
         kSecAttrAccount as String: "BetterSnap S3 uploads"]
    }

    /// Only non-credential fields are read on the main thread.
    static var destination: UploadDestination? {
        guard let data = UserDefaults.standard.data(forKey: setting),
              let value = try? JSONDecoder().decode(UploadDestination.self, from: data) else { return nil }
        return try? value.normalized()
    }

    static func read(matching destination: UploadDestination) throws -> UploadCredentials {
        var query = key
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var object: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &object) == errSecSuccess,
              let data = object as? Data,
              let account = try? JSONDecoder().decode(UploadCredentials.self, from: data),
              account.destination == destination else {
            throw UploadIssue("The upload keys are missing from the Keychain. Set up uploads again.")
        }
        return account
    }

    static func store(_ credentials: UploadCredentials) throws {
        try credentials.validate()
        let destination = try JSONEncoder().encode(credentials.destination)
        let payload = try JSONEncoder().encode(credentials)
        let changes = [kSecValueData as String: payload]
        var status = SecItemUpdate(key as CFDictionary, changes as CFDictionary)
        if status == errSecItemNotFound {
            var item = key
            item[kSecValueData as String] = payload
            item[kSecAttrLabel as String] = "BetterSnap S3 uploads"
            status = SecItemAdd(item as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw UploadIssue("The keys couldn’t be saved in the Keychain.") }
        UserDefaults.standard.set(destination, forKey: setting)
    }

    static func forget() throws {
        let status = SecItemDelete(key as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw UploadIssue("The keys couldn’t be removed from the Keychain.")
        }
        UserDefaults.standard.removeObject(forKey: setting)
    }
}
