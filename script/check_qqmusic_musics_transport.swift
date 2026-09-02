import CryptoKit
import Darwin
import Foundation

@main
private enum QQMusicMusicsContractProbe {
    private static let endpoint = URL(string: "https://u.y.qq.com/cgi-bin/musics.fcg")!
    private static let aesKey = Data([
        0xbd, 0x30, 0x5f, 0x10, 0xd0, 0xff, 0x74, 0xb6,
        0xef, 0x54, 0xda, 0xb8, 0x35, 0xb5, 0xe1, 0xcf,
    ])
    private static let responseKey: [UInt8] = [
        0x7a, 0x3f, 0x8c, 0x1d, 0x5e, 0x9b, 0x2f,
        0x0a, 0x6c, 0x4d, 0x7e, 0x8b, 0x1f, 0x3a,
        0x5c, 0x9d, 0x0e, 0x2b, 0x6f, 0x4a, 0x81,
    ]

    static func main() async {
        do {
            let payload = FileHandle.standardInput.readDataToEndOfFile()
            guard !payload.isEmpty,
                  JSONSerialization.isValidJSONObject(
                    try JSONSerialization.jsonObject(with: payload)
                  ) else {
                throw ProbeError.invalidPayload
            }

            var components = URLComponents(url: endpoint, resolvingAgainstBaseURL: false)!
            components.queryItems = [
                URLQueryItem(
                    name: "_",
                    value: String(Int64(Date().timeIntervalSince1970 * 1_000))
                ),
                URLQueryItem(name: "encoding", value: "ag-1"),
                URLQueryItem(name: "sign", value: sign(payload)),
            ]
            guard let url = components.url else { throw ProbeError.invalidURL }

            let sealed = try AES.GCM.seal(
                payload,
                using: SymmetricKey(data: aesKey),
                nonce: AES.GCM.Nonce()
            )
            guard let combined = sealed.combined else { throw ProbeError.encryptionFailed }

            var request = URLRequest(url: url)
            request.httpMethod = "POST"
            request.timeoutInterval = 30
            request.setValue(
                "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) "
                    + "AppleWebKit/537.36 Chrome/125.0.0.0 Safari/537.36",
                forHTTPHeaderField: "User-Agent"
            )
            request.setValue("https://y.qq.com", forHTTPHeaderField: "Origin")
            request.setValue("https://y.qq.com/", forHTTPHeaderField: "Referer")
            request.setValue("text/plain", forHTTPHeaderField: "Content-Type")
            request.httpBody = Data(combined.base64EncodedString().utf8)

            let configuration = URLSessionConfiguration.ephemeral
            configuration.httpShouldSetCookies = false
            configuration.httpCookieStorage = nil
            configuration.timeoutIntervalForRequest = 30
            configuration.timeoutIntervalForResource = 45
            let session = URLSession(configuration: configuration)
            let (encryptedResponse, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse,
                  (200..<300).contains(http.statusCode) else {
                throw ProbeError.httpFailure
            }

            let clearResponse = Data(encryptedResponse.enumerated().map { index, byte in
                byte ^ responseKey[index % responseKey.count]
            })
            _ = try JSONSerialization.jsonObject(with: clearResponse)
            FileHandle.standardOutput.write(clearResponse)
        } catch {
            FileHandle.standardError.write(
                Data("signed musics probe failed: \(error)\n".utf8)
            )
            exit(1)
        }
    }

    private static func sign(_ payload: Data) -> String {
        let digest = Array(Insecure.SHA1.hash(data: payload))
        let hex = Array(digest.map { String(format: "%02X", $0) }.joined())
        let prefix = [23, 14, 6, 36, 16, 40, 7, 19].compactMap {
            hex.indices.contains($0) ? hex[$0] : nil
        }
        let scramble: [UInt8] = [
            89, 39, 179, 150, 218, 82, 58, 252, 177, 52,
            186, 123, 120, 64, 242, 133, 143, 161, 121, 179,
        ]
        let middle = Data(zip(scramble, digest).map { pair in pair.0 ^ pair.1 })
            .base64EncodedString()
            .filter { $0 != "/" && $0 != "+" && $0 != "=" }
        let suffix = [16, 1, 32, 12, 19, 27, 8, 5].compactMap {
            hex.indices.contains($0) ? hex[$0] : nil
        }
        return ("zzc" + String(prefix) + middle + String(suffix)).lowercased()
    }

    private enum ProbeError: Error {
        case invalidPayload
        case invalidURL
        case encryptionFailed
        case httpFailure
    }
}
