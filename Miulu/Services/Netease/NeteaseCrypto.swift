import CommonCrypto
import CryptoKit
import Foundation

/// NetEase's request envelopes, implemented locally so the app talks directly
/// to the official web endpoints.
nonisolated enum NeteaseCrypto {
    private static let weapiKey = Data("0CoJUm6Qyw8W8jud".utf8)
    private static let weapiIV = Data("0102030405060708".utf8)

    // This key belongs to Miulu. Its corresponding RSA result was generated from
    // NetEase's public modulus and can therefore stay constant between requests.
    private static let miuluSecret = Data("elkNativeMusic26".utf8)
    private static let miuluSecretRSA =
        "ad43e98618b5e0bf8e496b0726d45cb8b842ec2a8b6633b1145f2f7950a763ab" +
        "1a269eeb45de03f3978d8db63e5b6a3d74cc08c66771b57dd6c139f46dd0eb67" +
        "dd8657dd6d28607aa68bd12fde5e8dcf99f17d85e081a5baabb11636562aa5489" +
        "1973ffeb7aa82af5fbf50027f141ae397659296124f2074a3c77e53de1975ee"

    private static let eapiKey = Data("e82ckenh8dichen8".utf8)
    private static let eapiSeparator = "-36cd479b6b5-"
    private static let artworkKey = Array("3go8&$8*3*3h0k(2)2".utf8)

    static func makeWEAPIForm(json: Data) throws -> [String: String] {
        let firstRound = try encryptAES(json, key: weapiKey, iv: weapiIV)
            .base64EncodedData()
        let params = try encryptAES(firstRound, key: miuluSecret, iv: weapiIV)
            .base64EncodedString()
        return ["params": params, "encSecKey": miuluSecretRSA]
    }

    static func makeEAPIForm(apiPath: String, json: Data) throws -> [String: String] {
        let payload = String(decoding: json, as: UTF8.self)
        let digestInput = "nobody\(apiPath)use\(payload)md5forencrypt"
        let digest = Insecure.MD5.hash(data: Data(digestInput.utf8))
            .map { String(format: "%02x", $0) }
            .joined()
        let envelope = apiPath + eapiSeparator + payload + eapiSeparator + digest
        let encrypted = try encryptAES(Data(envelope.utf8), key: eapiKey, iv: nil)
        return ["params": encrypted.map { String(format: "%02X", $0) }.joined()]
    }

    static func artworkURL(pictureID: Int64?) -> String? {
        guard let pictureID, pictureID > 0 else { return nil }
        let identifier = Array(String(pictureID).utf8)
        let encrypted = identifier.enumerated().map { index, byte in
            byte ^ artworkKey[index % artworkKey.count]
        }
        let digest = Data(Insecure.MD5.hash(data: Data(encrypted)))
        let token = digest.base64EncodedString()
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "+", with: "-")
        return "https://p1.music.126.net/\(token)/\(pictureID).jpg"
    }

    private static func encryptAES(_ plaintext: Data, key: Data, iv: Data?) throws -> Data {
        let outputCapacity = plaintext.count + kCCBlockSizeAES128
        var output = Data(count: outputCapacity)
        var bytesWritten = 0
        let options = iv == nil
            ? CCOptions(kCCOptionPKCS7Padding | kCCOptionECBMode)
            : CCOptions(kCCOptionPKCS7Padding)

        let status: CCCryptorStatus = output.withUnsafeMutableBytes { outputBytes in
            plaintext.withUnsafeBytes { plaintextBytes in
                key.withUnsafeBytes { keyBytes in
                    if let iv {
                        return iv.withUnsafeBytes { ivBytes in
                            CCCrypt(
                                CCOperation(kCCEncrypt),
                                CCAlgorithm(kCCAlgorithmAES),
                                options,
                                keyBytes.baseAddress,
                                key.count,
                                ivBytes.baseAddress,
                                plaintextBytes.baseAddress,
                                plaintext.count,
                                outputBytes.baseAddress,
                                outputCapacity,
                                &bytesWritten
                            )
                        }
                    }

                    return CCCrypt(
                        CCOperation(kCCEncrypt),
                        CCAlgorithm(kCCAlgorithmAES),
                        options,
                        keyBytes.baseAddress,
                        key.count,
                        nil,
                        plaintextBytes.baseAddress,
                        plaintext.count,
                        outputBytes.baseAddress,
                        outputCapacity,
                        &bytesWritten
                    )
                }
            }
        }

        guard status == kCCSuccess else {
            throw CryptoFailure.aes(status)
        }
        output.removeSubrange(bytesWritten..<output.count)
        return output
    }
}

nonisolated private enum CryptoFailure: LocalizedError, Sendable {
    case aes(CCCryptorStatus)

    var errorDescription: String? {
        switch self {
        case .aes(let status):
            "网易云请求加密失败（\(status)）"
        }
    }
}
