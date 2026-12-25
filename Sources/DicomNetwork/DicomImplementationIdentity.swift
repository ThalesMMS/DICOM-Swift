//
//  DicomImplementationIdentity.swift
//  DicomNetwork
//
//  The Implementation Class UID and Implementation Version Name an application announces in the User
//  Information of its association requests and acceptances (PS3.7 Annex D.3.3.2).
//
//  Thales Matheus Mendonça Santos — December 2026
//

import Foundation

/// The Implementation Class UID and Implementation Version Name an application announces in the User Information
/// of its association requests and acceptances (PS3.7 Annex D.3.3.2). An application sets its own on
/// `DicomDIMSEConnectionConfiguration` and `DicomStorageSCPConfiguration`; DICOM-Swift's stays the default.
public struct DicomImplementationIdentity: Equatable, Sendable {
    /// DICOM-Swift's own identity.
    public static let dicomSwift = DicomImplementationIdentity(uncheckedClassUID: DicomNetworkUID.implementationClass,
                                                               versionName: DicomNetworkUID.implementationVersion)

    public let classUID: String
    /// Nil sends no Implementation Version Name item, which PS3.7 leaves optional.
    public let versionName: String?

    /// Nil when `classUID` is not a UID of at most 64 characters, or `versionName` is not 1 to 16 printable ASCII
    /// characters (PS3.7 Annex D.3.3.2.3).
    public init?(classUID: String, versionName: String?) {
        let components = classUID.split(separator: ".", omittingEmptySubsequences: false)
        let isUID = classUID.utf8.count <= 64 && components.allSatisfy { component in
            !component.isEmpty && component.utf8.allSatisfy { (0x30...0x39).contains($0) }
                && (component.count == 1 || component.first != "0")
        }
        guard isUID else { return nil }
        if let versionName {
            let bytes = Array(versionName.utf8)
            guard (1...16).contains(bytes.count), bytes.allSatisfy({ (0x20...0x7E).contains($0) }) else { return nil }
        }
        self.init(uncheckedClassUID: classUID, versionName: versionName)
    }

    private init(uncheckedClassUID classUID: String, versionName: String?) {
        self.classUID = classUID
        self.versionName = versionName
    }
}
