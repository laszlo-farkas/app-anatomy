import CryptoKit
import Foundation
import Security

/// Reads a certificate through the Security framework rather than through a command's output.
///
/// Every field here comes from `SecCertificateCopyValues`, which returns the parsed X.509
/// structure keyed by object identifier. The alternative — running `security` or `codesign` and
/// reading what they print — would depend on a text format that is neither stable across
/// releases nor guaranteed to be in English.
enum SigningCertificateReader {
    static func read(_ certificate: SecCertificate, now: Date = Date()) -> SigningCertificate {
        let values = copyValues(certificate)
        let subject = name(values, kSecOIDX509V1SubjectName)
        let issuer = name(values, kSecOIDX509V1IssuerName)
        let from = date(values, kSecOIDX509V1ValidityNotBefore)
        let until = date(values, kSecOIDX509V1ValidityNotAfter)
        var commonName: CFString?
        SecCertificateCopyCommonName(certificate, &commonName)
        let key = SecCertificateCopyKey(certificate)
        let attributes = key.flatMap { SecKeyCopyAttributes($0) as? [String: Any] }
        return SigningCertificate(
            commonName: (commonName as String?)
                ?? field(subject, kSecOIDCommonName)
                ?? (SecCertificateCopySubjectSummary(certificate) as String?)
                ?? "Unnamed certificate",
            subject: description(subject),
            issuer: description(issuer),
            organization: field(subject, kSecOIDOrganizationName),
            organizationalUnit: field(subject, kSecOIDOrganizationalUnitName),
            serialNumber: serialNumber(certificate, values),
            fingerprintSHA256: fingerprint(certificate),
            validFrom: from,
            validUntil: until,
            publicKeyAlgorithm: algorithm(values, kSecOIDX509V1SubjectPublicKeyAlgorithm)
                ?? keyTypeName(attributes?[kSecAttrKeyType as String] as? String),
            keySizeBits: (attributes?[kSecAttrKeySizeInBits as String] as? NSNumber)?.intValue,
            signatureAlgorithm: algorithm(values, kSecOIDX509V1SignatureAlgorithm),
            state: SigningCertificate.state(from: from, until: until, now: now))
    }

    /// The chain as the signature carries it, leaf first, which is the order Security returns.
    static func chain(_ certificates: [SecCertificate], now: Date = Date()) -> [SigningCertificate] {
        certificates.map { read($0, now: now) }
    }

    // MARK: - Fields

    private static func copyValues(_ certificate: SecCertificate) -> [String: Any] {
        let keys = [kSecOIDX509V1SubjectName, kSecOIDX509V1IssuerName, kSecOIDX509V1SerialNumber,
                    kSecOIDX509V1ValidityNotBefore, kSecOIDX509V1ValidityNotAfter,
                    kSecOIDX509V1SubjectPublicKeyAlgorithm, kSecOIDX509V1SignatureAlgorithm] as CFArray
        return SecCertificateCopyValues(certificate, keys, nil) as? [String: Any] ?? [:]
    }

    /// A distinguished name arrives as a list of labelled parts; the labels are object
    /// identifiers, not localized strings, which is what makes them safe to match on.
    private static func name(_ values: [String: Any], _ key: CFString) -> [(label: String, value: String)] {
        guard let entry = values[key as String] as? [String: Any],
              let parts = entry[kSecPropertyKeyValue as String] as? [[String: Any]] else { return [] }
        return parts.compactMap { part in
            guard let label = part[kSecPropertyKeyLabel as String] as? String else { return nil }
            guard let value = string(part[kSecPropertyKeyValue as String]) else { return nil }
            return (label, value)
        }
    }

    private static func field(_ name: [(label: String, value: String)], _ oid: CFString) -> String? {
        name.first { $0.label == oid as String }?.value
    }

    private static func description(_ name: [(label: String, value: String)]) -> String? {
        guard !name.isEmpty else { return nil }
        let titles = ["2.5.4.3": "CN", "2.5.4.10": "O", "2.5.4.11": "OU", "2.5.4.6": "C",
                      "2.5.4.8": "ST", "2.5.4.7": "L"]
        return name.map { "\(titles[$0.label] ?? $0.label)=\($0.value)" }.joined(separator: ", ")
    }

    private static func date(_ values: [String: Any], _ key: CFString) -> Date? {
        guard let entry = values[key as String] as? [String: Any] else { return nil }
        if let value = entry[kSecPropertyKeyValue as String] as? Date { return value }
        // Dates arrive as CFAbsoluteTime — seconds from 2001 — rather than as CFDate.
        guard let seconds = (entry[kSecPropertyKeyValue as String] as? NSNumber)?.doubleValue else { return nil }
        return Date(timeIntervalSinceReferenceDate: seconds)
    }

    /// Prefers the raw DER integer, which is what a person comparing against Apple's records
    /// would be given, and falls back to whatever the parsed structure holds.
    private static func serialNumber(_ certificate: SecCertificate, _ values: [String: Any]) -> String? {
        if let data = SecCertificateCopySerialNumberData(certificate, nil) as Data? {
            return data.map { String(format: "%02X", $0) }.joined(separator: " ")
        }
        guard let entry = values[kSecOIDX509V1SerialNumber as String] as? [String: Any] else { return nil }
        return string(entry[kSecPropertyKeyValue as String])
    }

    private static func algorithm(_ values: [String: Any], _ key: CFString) -> String? {
        guard let entry = values[key as String] as? [String: Any] else { return nil }
        let oid: String?
        if let parts = entry[kSecPropertyKeyValue as String] as? [[String: Any]] {
            oid = parts.compactMap { string($0[kSecPropertyKeyValue as String]) }.first
        } else {
            oid = string(entry[kSecPropertyKeyValue as String])
        }
        guard let oid else { return nil }
        return algorithmNames[oid] ?? oid
    }

    private static func keyTypeName(_ type: String?) -> String? {
        guard let type else { return nil }
        if type == kSecAttrKeyTypeRSA as String { return "RSA" }
        if type == kSecAttrKeyTypeECSECPrimeRandom as String { return "Elliptic Curve" }
        return type
    }

    private static func string(_ value: Any?) -> String? {
        switch value {
        case let text as String: text
        case let number as NSNumber: number.stringValue
        case let data as Data: data.map { String(format: "%02X", $0) }.joined()
        default: nil
        }
    }

    static func fingerprint(_ certificate: SecCertificate) -> String {
        let data = SecCertificateCopyData(certificate) as Data
        return SHA256.hash(data: data).map { String(format: "%02X", $0) }.joined(separator: ":")
    }

    private static let algorithmNames: [String: String] = [
        "1.2.840.113549.1.1.1": "RSA",
        "1.2.840.113549.1.1.5": "SHA-1 with RSA",
        "1.2.840.113549.1.1.11": "SHA-256 with RSA",
        "1.2.840.113549.1.1.12": "SHA-384 with RSA",
        "1.2.840.113549.1.1.13": "SHA-512 with RSA",
        "1.2.840.10045.2.1": "Elliptic Curve",
        "1.2.840.10045.4.3.2": "ECDSA with SHA-256",
        "1.2.840.10045.4.3.3": "ECDSA with SHA-384",
        "1.2.840.10045.4.3.4": "ECDSA with SHA-512"
    ]
}
