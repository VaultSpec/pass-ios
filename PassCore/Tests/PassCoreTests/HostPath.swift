import Foundation
/// x86sim's iPhone sees this computer's files under /Volumes/SystemRoot.
func hostPath(_ path: String) -> String {
    let mounted = "/Volumes/SystemRoot" + path
    return FileManager.default.fileExists(atPath: mounted) ? mounted : path
}
