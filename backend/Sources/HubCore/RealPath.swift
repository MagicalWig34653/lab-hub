import Foundation

/// The path with all links resolved; `nil` if it does not exist.
package func realPath(_ path: String) -> String? {
    guard let p = realpath(path, nil) else { return nil }
    defer { free(p) }
    return String(cString: p)
}
