import Foundation

/// User-facing failures disclose limits and conditions, never imply that
/// an unsupported archive is malicious, safe, signed, or installable.
enum DownloadInspectionFailure {
    static func message(_ error: Error) -> String {
        switch error {
        case ArchiveZIPIndex.Rejection.archiveTooLarge:
            "Deep ZIP inspection supports archives up to 256 MiB. The container fingerprint and entry inventory remain available."
        case ArchiveZIPIndex.Rejection.unsupportedFormat:
            "This ZIP uses an unsupported format (such as ZIP64, encryption or split archives). The container was not extracted."
        case ArchiveZIPIndex.Rejection.ambiguousName, ArchiveZIPIndex.Rejection.invalidEntryType:
            "The ZIP contains ambiguous names or unsupported entry types. It was not extracted."
        case ArchiveZIPIndex.Rejection.malformed, ArchiveZIPIndex.Rejection.inconsistentHeaders, ArchiveZIPIndex.Rejection.invalidLayout:
            "The ZIP headers or record layout could not be verified. No contained app report is available."
        case ArchiveEntryPolicy.Rejection.sizeLimit, ArchiveEntryPolicy.Rejection.tooManyEntries,
             ArchiveEntryPolicy.Rejection.tooManyNodes, ArchiveZIPPayload.Rejection.stagingLimit,
             ContainedBundleTreeValidator.Failure.limit, DownloadedPKGInspection.Failure.limit:
            "The container exceeded a safe inspection size, entry-count or time limit. No complete contained app report is available."
        case let rejection as ArchiveEntryPolicy.Rejection:
            rejection == .invalidLimits ? "Inspection limits are invalid." :
                "The archive contains paths, aliases or entry types that cannot be safely reconstructed."
        case is ArchiveContainedLinkPolicy.Rejection, ArchiveZIPPayload.Rejection.invalidLinkTarget,
             ContainedBundleTreeValidator.Failure.unsupportedNode:
            "A contained link or filesystem node could not be safely validated. Its target was not opened."
        case ArchiveZIPPayload.Rejection.crcMismatch, ArchiveZIPPayload.Rejection.byteCountMismatch,
             ArchiveZIPPayload.Rejection.invalidStream, ArchiveZIPPayload.Rejection.trailingInput:
            "The ZIP payload integrity check failed. No contained app report is available."
        case PackageInspection.Failure.changedDuringInspection, ReviewedContainerSnapshot.Failure.changed,
             DownloadedPKGInspection.Failure.changed, ContainedBundleTreeValidator.Failure.changed:
            "The file changed during inspection. Select it again to review the current contents."
        case ReviewedContainerSnapshot.Failure.insufficientSpace:
            "There is not enough free disk space for a private inspection copy."
        case ReviewedContainerSnapshot.Failure.invalidInput:
            "The source could not be read as a regular file within the inspection size limit."
        case DownloadedDMGInspection.Failure.unsupportedImage:
            "This disk image requires an unsupported password, license or image feature. It was not opened."
        case DownloadedDMGInspection.Failure.invalidImage, DownloadedDMGInspection.Failure.invalidMount:
            "A verified read-only disk-image mount was unavailable."
        case DownloadedDMGInspection.Failure.cleanupUnverified, ArchiveZIPPayload.Rejection.stagingCleanup:
            "Private inspection cleanup could not be verified. No complete report is shown."
        case DownloadedPKGInspection.Failure.unsupported:
            "Deep installer inspection supports flat XAR packages. This package was not expanded."
        case DownloadedPKGInspection.Failure.expansionFailed:
            "The restricted macOS package expander could not safely read this container."
        default:
            "The container could not be inspected with the supported read-only tools. No complete report is available."
        }
    }
}
