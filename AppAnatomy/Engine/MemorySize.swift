import Foundation

/// How much memory a process is holding, written for a person.
///
/// Deliberately separate from `FileSize`, and not merged with it however alike the two look.
/// They are different quantities measured in the same unit: a file's size is counted in powers
/// of ten, the way the Finder reports it, and memory in powers of two, the way Activity Monitor
/// does. One megabyte of file is 1,000,000 bytes and one megabyte of memory is 1,048,576, so a
/// single formatter would be wrong in one of the two places every time. `ByteCountFormatter`
/// draws that distinction with `.file` and `.memory`, and this type keeps it.
///
/// What it corrects is the one case they get wrong identically: zero renders as **"Zero KB"**,
/// a rounded unit standing in for nothing. Everything above zero is left exactly as the system
/// words it — 41 bytes, 1 KB, 977 KB, 1,4 GB — because that wording is what the rest of macOS
/// shows for memory and disagreeing with it would be its own defect.
///
/// It also replaces three identical private `bytes(_:)` helpers that had been written separately
/// in the live pane, the process inspector and the live export.
enum MemorySize {
    /// The amount as a person reads it. Zero is "0 bytes", not "Zero KB".
    static func string(_ bytes: UInt64) -> String {
        string(Int64(clamping: bytes))
    }

    /// The same for a signed measurement, which is what the formatter itself takes.
    static func string(_ bytes: Int64) -> String {
        // A process holding nothing holds no bytes. Every formatter this app can reach spells
        // that as a rounded kilobyte, which reads as a measurement rather than as none.
        guard bytes != 0 else { return "0 bytes" }
        return ByteCountFormatter.string(fromByteCount: bytes, countStyle: .memory)
    }
}
