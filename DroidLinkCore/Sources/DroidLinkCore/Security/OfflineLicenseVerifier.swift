// Built with DroidLink by Vaibhav Tripathi.

import CryptoKit
import Foundation

/// Commercial & open licensing tiers matching `COMMERCIAL_LICENSE.md`.
public enum CommercialLicenseTier: String, Codable, CaseIterable, Sendable {
    /// Personal use, academic research, or open non-commercial forks under Option A of LICENSE.
    case personal = "personal"
    /// Indie / Startup paid or freemium distribution (< $100K ARR).
    case indieStartup = "indie_startup"
    /// Enterprise / Seat internal corporate deployment.
    case enterpriseSeat = "enterprise_seat"
    /// OEM / White-Label hardware bundling or custom SDK integration.
    case oemWhiteLabel = "oem_white_label"

    public var isCommercial: Bool {
        self != .personal
    }
}

/// Canonical offline license claims signed by the DroidLink licensor Ed25519 key (`FEAT-22`).
public struct DroidLinkLicensePayload: Equatable, Codable, Sendable {
    public let schemaVersion: Int
    public let licenseId: String
    public let licenseeName: String
    public let organization: String?
    public let tier: CommercialLicenseTier
    public let seatCount: Int
    public let features: [String]
    public let issuedAtEpochSeconds: Int64
    public let expiresAtEpochSeconds: Int64?
    public let minAppVersion: String?
    public let attributionNotice: String

    public init(
        schemaVersion: Int = 1,
        licenseId: String,
        licenseeName: String,
        organization: String? = nil,
        tier: CommercialLicenseTier,
        seatCount: Int = 1,
        features: [String] = ["*"],
        issuedAtEpochSeconds: Int64,
        expiresAtEpochSeconds: Int64? = nil,
        minAppVersion: String? = nil,
        attributionNotice: String? = nil
    ) {
        self.schemaVersion = schemaVersion
        self.licenseId = licenseId
        self.licenseeName = licenseeName
        self.organization = organization
        self.tier = tier
        self.seatCount = seatCount
        self.features = features
        self.issuedAtEpochSeconds = issuedAtEpochSeconds
        self.expiresAtEpochSeconds = expiresAtEpochSeconds
        self.minAppVersion = minAppVersion
        self.attributionNotice = attributionNotice ?? (
            tier.isCommercial
                ? OfflineEd25519LicenseVerifier.commercialAttributionNotice
                : OfflineEd25519LicenseVerifier.openSourceAttributionNotice
        )
    }

    public func allowsFeature(_ capability: String) -> Bool {
        features.contains("*") || features.contains(capability)
    }
}

/// Portable offline signed license envelope: `"DL1.<keyId>.<payloadBase64URL>.<signatureBase64URL>"`.
public struct SignedLicenseEnvelope: Equatable, Codable, Sendable {
    public static let formatPrefix = "DL1"

    public let keyId: String
    public let payloadBase64URL: String
    public let signatureBase64URL: String

    public init(keyId: String, payloadBase64URL: String, signatureBase64URL: String) {
        self.keyId = keyId
        self.payloadBase64URL = payloadBase64URL
        self.signatureBase64URL = signatureBase64URL
    }

    /// Exact message bytes covered by the Ed25519 signature (binds format version, keyId, and payload).
    public var signingMessageData: Data {
        Data("\(Self.formatPrefix).\(keyId).\(payloadBase64URL)".utf8)
    }

    public func toToken() -> String {
        "\(Self.formatPrefix).\(keyId).\(payloadBase64URL).\(signatureBase64URL)"
    }

    public static func parse(token: String) -> SignedLicenseEnvelope? {
        let trimmed = token.trimmingCharacters(in: .whitespacesAndNewlines)
        let parts = trimmed.split(separator: ".", omittingEmptySubsequences: false).map(String.init)
        guard parts.count == 4,
              parts[0] == formatPrefix,
              DroidLinkValidation.isSafeIdentifier(parts[1]),
              !parts[2].isEmpty,
              !parts[3].isEmpty else {
            return nil
        }
        return SignedLicenseEnvelope(
            keyId: parts[1],
            payloadBase64URL: parts[2],
            signatureBase64URL: parts[3]
        )
    }
}

public enum LicenseVerificationResult: Equatable, Sendable {
    case valid(payload: DroidLinkLicensePayload, keyId: String, attributionRequired: String)
    case expired(payload: DroidLinkLicensePayload, expiredAtEpochSeconds: Int64)
    case notYetValid(payload: DroidLinkLicensePayload, issuedAtEpochSeconds: Int64)
    case invalidSignature
    case unknownKeyId(String)
    case malformedFormat(String)
    case missingMandatoryAttribution

    public var isValid: Bool {
        if case .valid = self { return true }
        return false
    }
}

/// 100% Offline Ed25519 License Verifier (`FEAT-22`) matching `COMMERCIAL_LICENSE.md`.
/// Zero network requests, zero DRM servers, pure `CryptoKit` Curve25519/Ed25519 signature verification.
public struct OfflineEd25519LicenseVerifier: Sendable {
    public static let commercialAttributionNotice = "Powered by DroidLink — Created by Vaibhav Tripathi"
    public static let openSourceAttributionNotice = "Built with DroidLink by Vaibhav Tripathi"
    public static let ed25519PublicKeyLength = 32
    public static let ed25519SignatureLength = 64

    private let trustedPublicKeysByKeyId: [String: Data]

    public init(trustedPublicKeysByKeyId: [String: Data]) {
        self.trustedPublicKeysByKeyId = trustedPublicKeysByKeyId
    }

    public init(keyId: String, publicKey: Curve25519.Signing.PublicKey) {
        self.trustedPublicKeysByKeyId = [keyId: publicKey.rawRepresentation]
    }

    public init(keyId: String, publicKeyBase64URL: String) throws {
        guard let raw = DroidLinkBleSpec.decodeBase64URLNoPadding(publicKeyBase64URL),
              raw.count == Self.ed25519PublicKeyLength else {
            throw NSError(
                domain: "DroidLink.License",
                code: 1,
                userInfo: [NSLocalizedDescriptionKey: "Invalid 32-byte Ed25519 public key"]
            )
        }
        self.trustedPublicKeysByKeyId = [keyId: raw]
    }

    /// Deterministically signs a `DroidLinkLicensePayload` offline using an Ed25519 private key.
    public static func sign(
        payload: DroidLinkLicensePayload,
        privateKey: Curve25519.Signing.PrivateKey,
        keyId: String
    ) throws -> SignedLicenseEnvelope {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let payloadJSON = try encoder.encode(payload)
        let payloadB64 = DroidLinkBleSpec.encodeBase64URLNoPadding(payloadJSON)
        let signingInput = Data("\(SignedLicenseEnvelope.formatPrefix).\(keyId).\(payloadB64)".utf8)
        let signature = try privateKey.signature(for: signingInput)
        let sigB64 = DroidLinkBleSpec.encodeBase64URLNoPadding(signature)
        return SignedLicenseEnvelope(keyId: keyId, payloadBase64URL: payloadB64, signatureBase64URL: sigB64)
    }

    /// Verifies a compact `"DL1.<keyId>.<payload>.<sig>"` offline license token.
    public func verify(
        token: String,
        nowEpochSeconds: Int64 = Int64(Date().timeIntervalSince1970),
        clockSkewToleranceSeconds: Int64 = 300
    ) -> LicenseVerificationResult {
        guard let envelope = SignedLicenseEnvelope.parse(token: token) else {
            return .malformedFormat("Expected DL1.<keyId>.<payloadBase64URL>.<signatureBase64URL>")
        }
        return verify(
            envelope: envelope,
            nowEpochSeconds: nowEpochSeconds,
            clockSkewToleranceSeconds: clockSkewToleranceSeconds
        )
    }

    /// Verifies a parsed `SignedLicenseEnvelope` completely offline using Ed25519.
    public func verify(
        envelope: SignedLicenseEnvelope,
        nowEpochSeconds: Int64 = Int64(Date().timeIntervalSince1970),
        clockSkewToleranceSeconds: Int64 = 300
    ) -> LicenseVerificationResult {
        guard let rawKey = trustedPublicKeysByKeyId[envelope.keyId] else {
            return .unknownKeyId(envelope.keyId)
        }
        guard rawKey.count == Self.ed25519PublicKeyLength,
              let publicKey = try? Curve25519.Signing.PublicKey(rawRepresentation: rawKey) else {
            return .malformedFormat("Stored public key for \(envelope.keyId) is invalid")
        }
        guard let signatureData = DroidLinkBleSpec.decodeBase64URLNoPadding(envelope.signatureBase64URL),
              signatureData.count == Self.ed25519SignatureLength else {
            return .malformedFormat("Invalid 64-byte Ed25519 signature encoding")
        }
        guard publicKey.isValidSignature(signatureData, for: envelope.signingMessageData) else {
            return .invalidSignature
        }

        guard let payloadData = DroidLinkBleSpec.decodeBase64URLNoPadding(envelope.payloadBase64URL),
              let payload = try? JSONDecoder().decode(DroidLinkLicensePayload.self, from: payloadData) else {
            return .malformedFormat("Failed to decode signed license payload JSON")
        }

        guard payload.schemaVersion == 1,
              !payload.licenseId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !payload.licenseeName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              payload.seatCount >= 1 else {
            return .malformedFormat("Invalid license payload fields")
        }

        // Enforce mandatory attribution requirements from COMMERCIAL_LICENSE.md §2.
        let requiredAttribution = payload.tier.isCommercial
            ? Self.commercialAttributionNotice
            : Self.openSourceAttributionNotice
        guard payload.attributionNotice.contains(requiredAttribution) else {
            return .missingMandatoryAttribution
        }

        let skew = max(0, clockSkewToleranceSeconds)
        if payload.issuedAtEpochSeconds > nowEpochSeconds + skew {
            return .notYetValid(payload: payload, issuedAtEpochSeconds: payload.issuedAtEpochSeconds)
        }
        if let expiresAt = payload.expiresAtEpochSeconds, nowEpochSeconds > expiresAt {
            return .expired(payload: payload, expiredAtEpochSeconds: expiresAt)
        }

        return .valid(payload: payload, keyId: envelope.keyId, attributionRequired: requiredAttribution)
    }
}
