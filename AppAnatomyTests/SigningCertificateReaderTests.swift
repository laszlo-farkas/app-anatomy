import Foundation
import Security
import XCTest
#if canImport(AnatomyCore)
@testable import AnatomyCore
#else
@testable import App_Anatomy
#endif

/// Certificate parsing, checked against a certificate whose contents are a matter of record.
///
/// A fixture would prove only that the parser agrees with the fixture. The Apple Root CA is
/// better: it is on every Mac, its fields are published, and its SHA-256 fingerprint is a
/// constant that a wrong parser cannot accidentally produce. It is reached the way the inspector
/// reaches it — through the chain of a signed system application — so the test exercises the
/// same path the interface does.
final class SigningCertificateReaderTests: XCTestCase {

    /// The chain of a system application, or nothing if this Mac has none to read.
    private func systemChain() throws -> [SecCertificate] {
        let candidates = ["/System/Applications/Calculator.app", "/System/Library/CoreServices/Finder.app",
                          "/bin/ls"].map(URL.init(fileURLWithPath:))
        for url in candidates {
            var code: SecStaticCode?
            guard SecStaticCodeCreateWithPath(url as CFURL, [], &code) == errSecSuccess, let code else { continue }
            var dictionary: CFDictionary?
            guard SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &dictionary) == errSecSuccess,
                  let info = dictionary as? [String: Any],
                  let certificates = info[kSecCodeInfoCertificates as String] as? [SecCertificate],
                  !certificates.isEmpty else { continue }
            return certificates
        }
        throw XCTSkip("No signed system code with a certificate chain was readable on this Mac.")
    }

    func testAppleRootCertificateIsParsedFieldForField() throws {
        let chain = SigningCertificateReader.chain(try systemChain())
        XCTAssertGreaterThanOrEqual(chain.count, 2, "A system signature chains through an intermediate")

        let root = try XCTUnwrap(chain.last)
        XCTAssertEqual(root.commonName, "Apple Root CA")
        // Published values. A parser reading the wrong field cannot produce these by accident.
        XCTAssertEqual(root.fingerprintSHA256,
                       "B0:B1:73:0E:CB:C7:FF:45:05:14:2C:49:F1:29:5E:6E:DA:6B:CA:ED:7E:2C:68:C5:BE:91:B5:A1:10:01:F0:24")
        XCTAssertEqual(root.serialNumber, "02")
        XCTAssertEqual(root.organization, "Apple Inc.")
        XCTAssertEqual(root.organizationalUnit, "Apple Certification Authority")
        XCTAssertEqual(root.publicKeyAlgorithm, "RSA")
        XCTAssertEqual(root.keySizeBits, 2048)
        XCTAssertEqual(root.signatureAlgorithm, "SHA-1 with RSA")
        // The root is self-issued, which is what makes it a root.
        XCTAssertEqual(root.issuer?.contains("Apple Root CA"), true)
        XCTAssertEqual(root.subject?.contains("CN=Apple Root CA"), true)

        let from = try XCTUnwrap(root.validFrom)
        let until = try XCTUnwrap(root.validUntil)
        XCTAssertEqual(Calendar(identifier: .gregorian).component(.year, from: from), 2006)
        XCTAssertEqual(Calendar(identifier: .gregorian).component(.year, from: until), 2035)
        XCTAssertEqual(root.state, .valid)
    }

    /// The leaf is what the interface calls the signer, and the fields it shows must be there.
    func testLeafCertificateCarriesTheSigningIdentity() throws {
        let leaf = try XCTUnwrap(SigningCertificateReader.chain(try systemChain()).first)
        XCTAssertFalse(leaf.commonName.isEmpty)
        XCTAssertNotEqual(leaf.commonName, "Unnamed certificate")
        XCTAssertEqual(leaf.organization, "Apple Inc.")
        XCTAssertNotNil(leaf.issuer)
        XCTAssertNotNil(leaf.validFrom)
        XCTAssertNotNil(leaf.validUntil)
        // Sixty-four hex bytes, colon separated: the shape a person compares by eye.
        XCTAssertEqual(leaf.fingerprintSHA256.split(separator: ":").count, 32)
        XCTAssertTrue(leaf.fingerprintSHA256.allSatisfy { $0.isHexDigit || $0 == ":" })
        XCTAssertEqual(leaf.id, leaf.fingerprintSHA256)
    }

    /// Every certificate in a chain is distinct, and the order is leaf to root.
    func testChainIsOrderedAndDistinct() throws {
        let chain = SigningCertificateReader.chain(try systemChain())
        XCTAssertEqual(Set(chain.map(\.fingerprintSHA256)).count, chain.count)
        XCTAssertEqual(chain.last?.commonName, "Apple Root CA")
        XCTAssertNotEqual(chain.first?.commonName, "Apple Root CA")
        // Each certificate is issued by the next one along.
        for (certificate, issuer) in zip(chain, chain.dropFirst()) {
            let name = try XCTUnwrap(issuer.commonName)
            XCTAssertEqual(certificate.issuer?.contains(name), true,
                           "\(certificate.commonName) should be issued by \(name)")
        }
    }

    /// Validity is read against a given moment, so an expired certificate is a fact about a date.
    func testValidityIsJudgedAgainstTheMomentItIsAskedAbout() throws {
        let root = try XCTUnwrap(SigningCertificateReader.chain(try systemChain()).last)
        let before = try XCTUnwrap(root.validFrom).addingTimeInterval(-86_400)
        let after = try XCTUnwrap(root.validUntil).addingTimeInterval(86_400)
        let reread = SigningCertificateReader.read(try XCTUnwrap(systemChain().last), now: after)
        XCTAssertEqual(reread.state, .expired)
        XCTAssertEqual(SigningCertificateReader.read(try XCTUnwrap(systemChain().last), now: before).state,
                       .notYetValid)
        // The dates themselves do not move with the question.
        XCTAssertEqual(reread.validUntil, root.validUntil)
    }

    func testFingerprintIsStableAcrossReads() throws {
        let certificate = try XCTUnwrap(systemChain().first)
        XCTAssertEqual(SigningCertificateReader.fingerprint(certificate),
                       SigningCertificateReader.read(certificate).fingerprintSHA256)
    }
}
