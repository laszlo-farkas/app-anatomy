import Darwin
import Foundation

// MARK: - Filesystem object identity

/// Which filesystem object a descriptor refers to, independent of the name it was reached by.
///
/// A path is not an identity. Two hard links name one file, a rename moves a name onto another
/// object, and a descriptor outlives the directory entry it was opened through — so grouping
/// observations by text would merge things that are not the same and separate things that are.
/// The device and inode numbers are what the kernel itself uses, and they hold for as long as
/// the object exists, which is exactly the span one snapshot covers.
///
/// Deliberately a value and nothing more. Nothing resolves, caches or deduplicates by it here;
/// it is carried so that a later step can group by identity rather than by string.
struct FileObjectIdentity: Sendable, Equatable, Hashable, Codable, CustomStringConvertible {
    let deviceID: UInt32
    let inode: UInt64

    init(deviceID: UInt32, inode: UInt64) {
        self.deviceID = deviceID
        self.inode = inode
    }

    var description: String { "\(deviceID):\(inode)" }
}

// MARK: - Object kind

/// What sort of filesystem object a descriptor is open on, as the kernel classifies the vnode.
///
/// Read from `vi_type` rather than derived from the mode bits, because the kernel states it
/// directly and a derivation would be this inspector's opinion of the kernel's own answer.
///
/// A socket or a named pipe appearing here is a *classification*, not a routing decision: which
/// inspector owns a socket is a question for a later step, and until it is settled a socket
/// descriptor is recorded as what it is rather than dropped as though it did not exist.
enum VnodeKind: String, Sendable, Equatable, Hashable, Codable, CaseIterable {
    case regularFile = "File"
    case directory = "Folder"
    case symbolicLink = "Symbolic Link"
    case characterDevice = "Character Device"
    case blockDevice = "Block Device"
    case namedPipe = "Named Pipe"
    case socket = "Socket"
    case unknown = "Unknown"

    /// The kernel's `enum vtype` from `sys/vnode.h`, which is reported as a bare integer through
    /// `libproc` and is written out here rather than imported, because the enumeration itself is
    /// not surfaced to Swift.
    init(vnodeType: Int32) {
        self = switch vnodeType {
        case 1: .regularFile        // VREG
        case 2: .directory          // VDIR
        case 3: .blockDevice        // VBLK
        case 4: .characterDevice    // VCHR
        case 5: .symbolicLink       // VLNK
        case 6: .socket             // VSOCK
        case 7: .namedPipe          // VFIFO
        default: .unknown           // VNON, VBAD, VSTR, VCPLX and anything added later
        }
    }
}

// MARK: - Access mode

/// Whether a descriptor was opened for reading, for writing, or for both.
///
/// Note what this is *not*. It is the access the process asked for when it opened the object,
/// which is a fact about the descriptor; it is not evidence that anything has been read or
/// written through it. A descriptor open for writing may never be written to.
enum OpenFileAccessMode: String, Sendable, Equatable, Hashable, Codable, CaseIterable {
    case read = "Read"
    case write = "Write"
    case readWrite = "Read/Write"

    /// Decodes the kernel's own flag word, which is not the one `open(2)` takes.
    ///
    /// This is the trap in the whole descriptor interface. `open(2)` encodes access as
    /// `O_RDONLY = 0`, `O_WRONLY = 1`, `O_RDWR = 2`, but what `libproc` reports back is the
    /// file's `fg_flag`, where reading and writing are separate bits: `FREAD = 0x1` and
    /// `FWRITE = 0x2`. The two encodings are offset by one, so a decoder that compared against
    /// the `O_*` constants would report every read-only descriptor as write-only and every
    /// write-only one as read/write — confidently, and in exactly the wrong direction.
    ///
    /// Only the two access bits are looked at. The rest of the word carries the other flags the
    /// descriptor was opened with, so a file opened `O_WRONLY | O_APPEND` arrives as `0xa` and
    /// has to stay a write rather than becoming a read/write because a high bit was set.
    init?(kernelOpenFlags flags: UInt32) {
        switch flags & 0x3 {
        case 0x1: self = .read
        case 0x2: self = .write
        case 0x3: self = .readWrite
        default: return nil
        }
    }

    var symbol: String {
        switch self {
        case .read: "arrow.down.doc"
        case .write: "arrow.up.doc"
        case .readWrite: "arrow.up.arrow.down"
        }
    }
}

// MARK: - Descriptor

/// One filesystem object a process holds open, as the kernel described it at one instant.
///
/// This is an operating-system observation and nothing else. There is deliberately no bundle
/// relationship on it, no application ownership, no uninstall bearing and no display label: a
/// descriptor says that this process has this object open, and every question about what that
/// *means* for the application belongs to a layer that has more than a descriptor to go on.
///
/// Two identities, kept apart because conflating them is the classic bug here. `id` identifies
/// this *observation* — a process and one of its descriptor numbers — and is worthless the
/// moment the descriptor closes, because the kernel hands the number straight back out.
/// `object` identifies the *file*, and two descriptors on one file share it whether they were
/// opened through the same name or not.
struct OpenFileDescriptor: Identifiable, Sendable, Equatable {
    /// PID *and* start time, so a number the kernel reissues reads as a different process.
    let process: ProcessIdentity
    /// The descriptor number. An index into one process's table at one moment, never an
    /// identity for the file: see `object` for that.
    let descriptor: Int32
    /// The path the kernel reports for the vnode.
    ///
    /// This is the *resolved* path, and the distinction matters. A descriptor refers to a vnode,
    /// and by the time the kernel can name it every symbolic link has been followed — so a
    /// process that opened `~/link.db` is reported against the real file it pointed at. What
    /// string the process passed to `open()` is not recorded anywhere and is never claimed here.
    let path: String
    /// False when the kernel returned something that cannot be read as a whole path. The
    /// reported path is kept as it came rather than being completed by guesswork.
    let isPathComplete: Bool
    let kind: VnodeKind
    let object: FileObjectIdentity
    /// Directory entries pointing at the object. Zero means the last name was removed while the
    /// descriptor stayed open.
    let linkCount: UInt16
    /// The size the vnode reported, for regular files.
    ///
    /// Observed vnode metadata, not the size of a path anybody could go and look at now: for a
    /// file whose name has been removed it is the size of an object that no longer appears in
    /// any directory, which is a real measurement of a thing with no name.
    let sizeBytes: Int64?
    /// What the descriptor was opened for, where the flag word says so.
    let access: Determination<OpenFileAccessMode>
    let observedAt: Date

    init(process: ProcessIdentity, descriptor: Int32, path: String, isPathComplete: Bool,
         kind: VnodeKind, object: FileObjectIdentity, linkCount: UInt16, sizeBytes: Int64?,
         access: Determination<OpenFileAccessMode>, observedAt: Date) {
        self.process = process
        self.descriptor = descriptor
        self.path = path
        self.isPathComplete = isPathComplete
        self.kind = kind
        self.object = object
        self.linkCount = linkCount
        self.sizeBytes = sizeBytes
        self.access = access
        self.observedAt = observedAt
    }

    /// Identifies this observation, not the file. The descriptor number is in it precisely
    /// because two descriptors of one process on one file are two observations.
    var id: String { "\(process.pid)\u{1}\(process.startedAt?.timeIntervalSince1970 ?? 0)\u{1}\(descriptor)" }

    /// Whether the object's last directory entry is gone while this descriptor keeps it alive.
    ///
    /// Read from the kernel's own link count. Deliberately not from asking the filesystem
    /// whether the path exists: that question is answered by a different call at a different
    /// moment about a name rather than about this object, and a path recreated in between would
    /// make it answer "no" about a file that is perfectly present.
    var isDeletedButOpen: Bool { linkCount == 0 }
}

// MARK: - Per-process reading

/// What asking one process for its open filesystem objects produced.
///
/// The determination is per process on purpose. An application is several processes, and one of
/// them being refused is not a reason to throw away what the others answered — so a refusal, an
/// exit and a successful reading sit side by side in a list rather than collapsing into one
/// verdict for the application. Whoever aggregates them decides what to make of that; nothing
/// here decides it for them, and there is no partial-result type standing between the two.
///
/// `known([])` means the kernel was asked and this process holds no filesystem object open. It
/// is a complete answer, and it is not the same fact as any of the absences.
struct ProcessFileReading: Identifiable, Sendable {
    let process: ProcessIdentity
    let processName: String
    /// The bundle-relative component the process runs from, carried straight through from the
    /// process inspector rather than worked out again here.
    let component: String?
    /// How firmly this process was established to belong to the inspected application, carried
    /// through the same way and for the same reason.
    ///
    /// Nothing in this inspector reads it or acts on it, and it changes no reading: whether the
    /// process belongs to the application is a different question from what it held open, and
    /// the answer to the second is exactly as firm either way. It travels here so that whatever
    /// adds these readings up — a pane, a document, a script — can say whose descriptors it
    /// counted, instead of presenting one population as another.
    let ownership: RelationshipConfidence
    let descriptors: Determination<[OpenFileDescriptor]>
    /// Every descriptor the kernel listed, whatever it turned out to be.
    let listedDescriptorCount: Int
    /// Descriptors that are sockets. Counted rather than described, so that a pane can say how
    /// much of this process's activity is somewhere else instead of quietly showing less than
    /// the process has open. Which inspector owns them is settled in a later step.
    let socketDescriptorCount: Int
    /// Filesystem descriptors the kernel listed and would no longer describe a moment later.
    /// Ordinary runtime churn rather than a failure, and never an error on its own.
    let volatileDescriptorCount: Int
    /// Filesystem descriptors the kernel described without a path. Nothing is invented for them.
    let unnamedDescriptorCount: Int
    let observedAt: Date

    init(process: ProcessIdentity, processName: String, component: String? = nil,
         ownership: RelationshipConfidence = .confirmed,
         descriptors: Determination<[OpenFileDescriptor]>, listedDescriptorCount: Int = 0,
         socketDescriptorCount: Int = 0, volatileDescriptorCount: Int = 0,
         unnamedDescriptorCount: Int = 0, observedAt: Date) {
        self.process = process
        self.processName = processName
        self.component = component
        self.ownership = ownership
        self.descriptors = descriptors
        self.listedDescriptorCount = listedDescriptorCount
        self.socketDescriptorCount = socketDescriptorCount
        self.volatileDescriptorCount = volatileDescriptorCount
        self.unnamedDescriptorCount = unnamedDescriptorCount
        self.observedAt = observedAt
    }

    var id: ProcessIdentity { process }

    /// The objects this process holds open, or an empty list when there is no answer. For
    /// counting only — a caller that needs to tell "none" from "not established" reads
    /// `descriptors` itself, which is why this is not named anything like `files`.
    var knownDescriptors: [OpenFileDescriptor] { descriptors.value ?? [] }
}
