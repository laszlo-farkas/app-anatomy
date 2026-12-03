import Darwin
import Foundation

extension URL {
    /// The path with every symbolic link resolved, as the kernel reports it.
    ///
    /// `resolvingSymlinksInPath` is not enough: Foundation deliberately leaves `/var`, `/tmp`
    /// and `/etc` alone, while `libproc` returns `/private/var/…`. Comparing a bundle root
    /// against process and descriptor paths therefore has to go through `realpath`, or an
    /// application under any symlinked root looks as though nothing belongs to it.
    var canonicalPath: String {
        let path = standardizedFileURL.path
        guard let resolved = realpath(path, nil) else { return path }
        defer { free(resolved) }
        return String(cString: resolved)
    }

    /// The canonical path with a trailing separator, for prefix containment tests.
    var canonicalPrefix: String {
        let path = canonicalPath
        return path.hasSuffix("/") ? path : path + "/"
    }
}
