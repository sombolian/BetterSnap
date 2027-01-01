import Foundation

/// Offline request fixtures only. No Keychain or network calls.
@main
enum UploadTests {
    static func main() throws {
        // Published, nonfunctional AWS examples for GET and PUT Object.
        // https://docs.aws.amazon.com/AmazonS3/latest/developerguide/sig-v4-header-based-auth.html
        let d = UploadDestination(bucket: "examplebucket")
        let demo = UploadCredentials(destination: d, accessID: "AKIAIOSFODNN7EXAMPLE",
                                     secret: "wJalrXUtnFEMI/K7MDENG/bPxRfiCYEXAMPLEKEY", token: "")
        let timestamp = ISO8601DateFormatter().date(from: "2013-05-24T00:00:00Z")!
        let base = "https://examplebucket.s3.amazonaws.com/"
        let get = try UploadSigner.request(url: URL(string: base + "test.txt")!, data: Data(),
            credentials: demo, date: timestamp, method: "GET", headers: ["range": "bytes=0-9"])
        let put = try UploadSigner.request(url: URL(string: base + UploadDestination.uriEncode("test$file.text"))!,
            data: Data("Welcome to Amazon S3.".utf8), credentials: demo, date: timestamp,
            headers: ["date": "Fri, 24 May 2013 00:00:00 GMT", "x-amz-storage-class": "REDUCED_REDUNDANCY"])
        let prefix = "AWS4-HMAC-SHA256 Credential=AKIAIOSFODNN7EXAMPLE/20130524/us-east-1/s3/aws4_request,SignedHeaders="
        precondition(get.value(forHTTPHeaderField: "Authorization") == prefix +
            "host;range;x-amz-content-sha256;x-amz-date,Signature=f0e8bdb87c964420e857bd35b5d6ed310bd44f0170aba48dd91039c6036bdb41")
        precondition(put.value(forHTTPHeaderField: "Authorization") == prefix +
            "date;host;x-amz-content-sha256;x-amz-date;x-amz-storage-class,Signature=98ad721746da40c64f1a55b78f14c238d841ea1380cd77a1b5971af0ece108bd")

        let id = UUID()
        let file = id.uuidString.lowercased() + ".png"
        let standard = try d.urls(id: id)
        precondition(standard.put == standard.link)
        precondition(standard.link.absoluteString == "https://examplebucket.s3.us-east-1.amazonaws.com/screenshots/" + file)
        var tested = UploadDestination(bucket: "my.bucket", region: "auto", endpoint: "https://storage.example.org:8443/",
                                        prefix: "/a+b/é #/", linkBase: "https://cdn.example.org:443")
        let custom = try tested.urls(id: id)
        let suffix = "/a%2Bb/%C3%A9%20%23/" + file
        precondition(custom.put.absoluteString == "https://storage.example.org:8443/my.bucket" + suffix)
        precondition(custom.link.absoluteString == "https://cdn.example.org" + suffix)
        let temp = UploadCredentials(destination: tested, accessID: "example", secret: "sampleSecret", token: "session")
        let signed = try UploadSigner.request(url: custom.put, data: Data(), credentials: temp)
        precondition(signed.httpMethod == "PUT" && signed.httpShouldHandleCookies == false)
        precondition(signed.value(forHTTPHeaderField: "x-amz-security-token") == "session")
        precondition(signed.value(forHTTPHeaderField: "Authorization")?.contains("x-amz-security-token") == true)
        precondition(signed.value(forHTTPHeaderField: "x-amz-acl") == nil)
        precondition(signed.value(forHTTPHeaderField: "Content-Type") == "image/png")
        precondition(!signed.url!.absoluteString.contains("session"))
        precondition(!signed.allHTTPHeaderFields!.values.contains(where: { $0.contains(temp.secret) }))
        for address in ["http://storage.example.org", "https://u:p@example.org", "https://example.org/path",
                        "https://x.example.org?q", "https://example.org#fragment", "https://example.org:0",
                        "https://bad\\.example.org", "https://x.example.org%00", "https://foo\n.example.org"] {
            tested.endpoint = address
            precondition((try? tested.urls(id: id)) == nil)
            tested.endpoint = ""
            tested.linkBase = address
            precondition((try? tested.urls(id: id)) == nil)
            tested.linkBase = ""
        }
        for bucket in ["UPPER", "ab", "a..b", ".bucket", "bucket.", "-bad", "bad-", "x/y", "x@y", "e%40x"] {
            precondition((try? UploadDestination(bucket: bucket).urls(id: id)) == nil)
        }
        for folder in ["../../a", "one/./b", "one//two", "one\ntwo", String(repeating: "z", count: 961)] {
            tested.prefix = folder
            precondition((try? tested.urls(id: id)) == nil)
        }
        let malformed = UploadCredentials(destination: d, accessID: "example", secret: "secret", token: "line\r\nbreak")
        precondition((try? malformed.validate()) == nil)
        print("Passed S3 request signing, destination handling and credential validation tests")
    }
}
