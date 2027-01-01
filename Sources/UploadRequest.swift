import CryptoKit
import Foundation

struct UploadIssue: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
}

/// Safe for defaults. Credentials and an authoritative copy live together in Keychain.
struct UploadDestination: Codable, Equatable {
    var bucket = ""
    var region = "us-east-1"
    var endpoint = ""
    var pathStyle = false
    var prefix = "screenshots"
    var linkBase = ""

    func normalized() throws -> Self {
        func clean(_ s: String) -> String { s.trimmingCharacters(in: .whitespacesAndNewlines) }
        var result = self
        result.bucket = clean(bucket)
        result.region = clean(region)
        result.prefix = clean(prefix).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        result.endpoint = clean(endpoint)
        result.linkBase = clean(linkBase)
        guard (3...63).contains(result.bucket.utf8.count),
              result.bucket.split(separator: ".", omittingEmptySubsequences: false).allSatisfy({
                  $0.wholeMatch(of: #/[a-z0-9]([a-z0-9-]*[a-z0-9])?/#) != nil
              }) else {
            throw UploadIssue("Use a DNS-compatible bucket name of 3 to 63 characters.")
        }
        guard result.region.utf8.count <= 63,
              result.region.wholeMatch(of: #/[a-z0-9]([a-z0-9-]*[a-z0-9])?/#) != nil else {
            throw UploadIssue("Enter the signing region, such as us-east-1 or auto.")
        }
        if !result.prefix.isEmpty {
            guard result.prefix.utf8.count <= 960,
                  result.prefix.rangeOfCharacter(from: .controlCharacters) == nil,
                  result.prefix.split(separator: "/", omittingEmptySubsequences: false)
                    .allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }) else {
                throw UploadIssue("Use a short folder path without empty, . or .. components.")
            }
        }
        if !result.endpoint.isEmpty {
            result.endpoint = try Self.origin(result.endpoint)
        }
        if !result.linkBase.isEmpty {
            result.linkBase = try Self.origin(result.linkBase)
        }
        // Standard S3 wildcard certificates cannot cover dotted bucket names.
        if result.bucket.contains(".") { result.pathStyle = true }
        return result
    }

    private static func origin(_ input: String) throws -> String {
        let message = UploadIssue("Use an HTTPS origin without a path, such as https://storage.example.com.")
        guard input.utf8.allSatisfy({ $0 > 32 && $0 < 127 }),
              !input.contains("%"), !input.contains("\\"),
              let c = URLComponents(string: input), c.scheme?.lowercased() == "https",
              let host = c.host, !host.isEmpty, host.utf8.count <= 253,
              c.user == nil, c.password == nil, c.query == nil, c.fragment == nil,
              c.path.isEmpty || c.path == "/", (1...65535).contains(c.port ?? 443),
              host.split(separator: ".", omittingEmptySubsequences: false).allSatisfy({
                  $0.utf8.count <= 63 && $0.wholeMatch(of: #/[A-Za-z0-9]([A-Za-z0-9-]*[A-Za-z0-9])?/#) != nil
              }) else { throw message }
        let port = c.port.flatMap { $0 == 443 ? nil : ":\($0)" } ?? ""
        return "https://\(host.lowercased())\(port)"
    }

    /// Resolve the exact destination before asking the user to confirm.
    func urls(id: UUID) throws -> (put: URL, link: URL) {
        let d = try normalized()
        let origin = d.endpoint.isEmpty ? "https://s3.\(d.region).amazonaws.com" : d.endpoint
        let base = d.pathStyle ? "\(origin)/\(d.bucket)" : "https://\(d.bucket).\(origin.dropFirst(8))"
        let object = [d.prefix, id.uuidString.lowercased() + ".png"].filter { !$0.isEmpty }.joined(separator: "/")
        let path = "/" + Self.uriEncode(object)
        guard let put = URL(string: base + path),
              let link = URL(string: (d.linkBase.isEmpty ? base : d.linkBase) + path)
        else { throw UploadIssue("Check the bucket and server addresses.") }
        return (put, link)
    }

    // S3 requires uppercase hexadecimal escapes, with slashes preserved inside keys.
    static func uriEncode(_ text: String) -> String {
        let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~/")
        return text.addingPercentEncoding(withAllowedCharacters: allowed)!
    }
}

struct UploadCredentials: Codable {
    let destination: UploadDestination
    let accessID: String
    let secret: String
    let token: String

    func validate() throws {
        guard !accessID.isEmpty, !secret.isEmpty,
              accessID.utf8.count <= 256, secret.utf8.count <= 2048, token.utf8.count <= 16384,
              [accessID, secret, token].allSatisfy({ $0.utf8.allSatisfy { $0 > 32 && $0 < 127 } }),
              !accessID.contains(where: { ",/=".contains($0) }) else {
            throw UploadIssue("Enter the access key ID and secret. Check for spaces or line breaks.")
        }
        if accessID.hasPrefix("ASIA") && token.isEmpty {
            throw UploadIssue("Temporary AWS credentials require a session token.")
        }
    }
}

/// AWS Signature Version 4 for single-part S3 requests with a signed payload.
/// https://docs.aws.amazon.com/AmazonS3/latest/developerguide/sig-v4-header-based-auth.html
enum UploadSigner {
    private static func hex(_ bytes: some Sequence<UInt8>) -> String {
        bytes.map { String(format: "%02x", $0) }.joined()
    }

    static func request(url: URL, data: Data, credentials: UploadCredentials, date: Date = Date(),
                        method: String = "PUT", headers: [String: String] = ["content-type": "image/png"]) throws -> URLRequest {
        try credentials.validate()
        guard let c = URLComponents(url: url, resolvingAgainstBaseURL: false),
              c.scheme == "https", let host = c.host, c.user == nil, c.password == nil,
              c.query == nil, c.fragment == nil else { throw UploadIssue("Invalid storage URL.") }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyyMMdd'T'HHmmss'Z'"
        let timestamp = formatter.string(from: date)
        let day = String(timestamp.prefix(8))
        let region = credentials.destination.region
        let scope = [day, region, "s3", "aws4_request"]
        let scopeString = scope.joined(separator: "/")
        let payloadHash = hex(SHA256.hash(data: data))
        var fields = headers
        fields["host"] = host + (c.port.map { ":\($0)" } ?? "")
        fields["x-amz-date"] = timestamp
        fields["x-amz-content-sha256"] = payloadHash
        if !credentials.token.isEmpty { fields["x-amz-security-token"] = credentials.token }
        let names = fields.keys.sorted()
        let signed = names.joined(separator: ";")
        let canonicalHeaders = names.map { "\($0):\(fields[$0]!)\n" }.joined()
        let canonical = [method, c.percentEncodedPath, "", canonicalHeaders, signed, payloadHash].joined(separator: "\n")
        let algorithm = "AWS4-HMAC-SHA256"
        let message = [algorithm, timestamp, scopeString, hex(SHA256.hash(data: Data(canonical.utf8)))].joined(separator: "\n")
        var key = SymmetricKey(data: Data(("AWS4" + credentials.secret).utf8))
        for part in scope {
            key = SymmetricKey(data: Data(HMAC<SHA256>.authenticationCode(for: Data(part.utf8), using: key)))
        }
        let signature = hex(HMAC<SHA256>.authenticationCode(for: Data(message.utf8), using: key))
        let credential = "\(credentials.accessID)/\(scopeString)"
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.httpShouldHandleCookies = false
        for (name, value) in fields where name != "host" {
            request.setValue(value, forHTTPHeaderField: name)
        }
        request.setValue("\(algorithm) Credential=\(credential),SignedHeaders=\(signed),Signature=\(signature)",
                         forHTTPHeaderField: "Authorization")
        return request
    }
}
