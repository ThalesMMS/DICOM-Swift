//
//  DicomSegmentationBuildOptions.swift
//  DicomSEG
//
//  Patient, study, equipment and content provenance a built Segmentation carries beyond the segment model.
//
//  Thales Matheus Mendonça Santos — December 2026
//

import DicomObjects

/// Patient, study, equipment and content provenance the Segmentation IOD (PS3.3 A.51) requires
/// beyond the segment model. Type 2 identification defaults to empty values; the Enhanced General
/// Equipment values default to this library; Content Date/Time default to the build time.
public struct DicomSegmentationBuildOptions: Sendable, Equatable {
    public var patientName: String
    public var patientID: String
    public var patientBirthDate: String
    public var patientSex: String
    public var studyDate: String
    public var studyTime: String
    public var referringPhysicianName: String
    public var studyID: String
    public var accessionNumber: String
    public var seriesNumber: Int
    public var instanceNumber: Int
    public var contentDate: String?
    public var contentTime: String?
    public var timezoneOffsetFromUTC: String?
    public var contentDescription: String
    public var contentCreatorName: String?
    public var manufacturer: String
    public var manufacturerModelName: String
    public var deviceSerialNumber: String
    public var softwareVersions: String
    public var positionReferenceIndicator: String
    /// Dimension Organization UID; derived from the SOP Instance UID when nil.
    public var dimensionOrganizationUID: String?
    /// Segment Algorithm Type, property category and type used when a segment does not state them.
    public var defaultAlgorithmType: String?
    public var defaultPropertyCategory: DicomCodedConcept?
    public var defaultPropertyType: DicomCodedConcept?
    /// Referenced Instance Sequence content per referenced series; a single referenced series
    /// collects the frames' source images when this map is empty.
    public var referencedInstancesBySeries: [String: [DicomSourceImageReference]]
    /// Series Description (0008,103E), written when set.
    public var seriesDescription: String?
    /// Specific Character Set (0008,0005), written when set; text values are encoded with it.
    public var specificCharacterSet: String?

    public init(
        patientName: String = "",
        patientID: String = "",
        patientBirthDate: String = "",
        patientSex: String = "",
        studyDate: String = "",
        studyTime: String = "",
        referringPhysicianName: String = "",
        studyID: String = "",
        accessionNumber: String = "",
        seriesNumber: Int = 1,
        instanceNumber: Int = 1,
        contentDate: String? = nil,
        contentTime: String? = nil,
        timezoneOffsetFromUTC: String? = nil,
        contentDescription: String = "",
        contentCreatorName: String? = nil,
        manufacturer: String = "DICOM-Swift",
        manufacturerModelName: String = "DicomSegmentationBuilder",
        deviceSerialNumber: String = "DICOM-Swift",
        softwareVersions: String = "DICOM-Swift",
        positionReferenceIndicator: String = "",
        dimensionOrganizationUID: String? = nil,
        defaultAlgorithmType: String? = nil,
        defaultPropertyCategory: DicomCodedConcept? = nil,
        defaultPropertyType: DicomCodedConcept? = nil,
        referencedInstancesBySeries: [String: [DicomSourceImageReference]] = [:]
    ) {
        self.patientName = patientName
        self.patientID = patientID
        self.patientBirthDate = patientBirthDate
        self.patientSex = patientSex
        self.studyDate = studyDate
        self.studyTime = studyTime
        self.referringPhysicianName = referringPhysicianName
        self.studyID = studyID
        self.accessionNumber = accessionNumber
        self.seriesNumber = seriesNumber
        self.instanceNumber = instanceNumber
        self.contentDate = contentDate?.dicomSegNonEmptyValue
        self.contentTime = contentTime?.dicomSegNonEmptyValue
        self.timezoneOffsetFromUTC = timezoneOffsetFromUTC?.dicomSegNonEmptyValue
        self.contentDescription = contentDescription
        self.contentCreatorName = contentCreatorName?.dicomSegNonEmptyValue
        self.manufacturer = manufacturer
        self.manufacturerModelName = manufacturerModelName
        self.deviceSerialNumber = deviceSerialNumber
        self.softwareVersions = softwareVersions
        self.positionReferenceIndicator = positionReferenceIndicator
        self.dimensionOrganizationUID = dimensionOrganizationUID?.dicomSegNonEmptyValue
        self.defaultAlgorithmType = defaultAlgorithmType?.dicomSegNonEmptyValue
        self.defaultPropertyCategory = defaultPropertyCategory
        self.defaultPropertyType = defaultPropertyType
        self.referencedInstancesBySeries = referencedInstancesBySeries
    }
}
