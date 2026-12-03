import Foundation

/// How many bytes a filesystem object holds, written for a person.
///
/// Deliberately named for the quantity it formats rather than for formatting in general. Byte
/// counts in this app come from two different domains — what a file occupies and what a process
/// has resident — and they are not interchangeable: `ByteCountFormatter`'s memory style counts in
/// powers of two and its file style in powers of ten, so the same number reads differently and
/// correctly in each. This one is for files, bundles, components, Mach-O slices and anything else
/// measured on disk.
///
/// It exists for one defect. `ByteCountFormatter` renders zero as **"Zero KB"**, which appeared in
/// the interface directly beside "410 bytes" — the same kind of answer written two ways, and the
/// larger one reading as the more precise. Measured across the range, zero is the *only* value it
/// gets wrong: 1 is "1 byte", 410 is "410 bytes", 1.5 GB is "1,5 GB". So this corrects that one
/// case and delegates everything else, rather than inventing a second formatter to disagree with
/// the system's.
enum FileSize {
    /// The size as a person reads it. Zero is "0 bytes", not "Zero KB".
    ///
    /// One function and no optional overload on purpose: `Int64` promotes to `Int64?`, so a pair
    /// would be ambiguous at every call site that passes a plain measurement. A caller holding an
    /// optional decides for itself what an unmeasured size should say, which is a sentence this
    /// type has no business choosing.
    static func string(_ bytes: Int64) -> String {
        // Written out rather than formatted, because every formatter this app can reach spells
        // zero as a rounded unit. A file that holds nothing holds no bytes.
        guard bytes != 0 else { return "0 bytes" }
        return ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }
}
