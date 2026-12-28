import Foundation

package enum FileKindFilter: String, CaseIterable, Identifiable {
    case all = "Tous"
    case video = "Vidéos"
    case installer = "Images disque"
    case archive = "Archives"
    case media = "Photos et audio"
    case other = "Autres"
    package var id: Self { self }

    private static let extensions: [FileKindFilter: Set<String>] = [
        .video: ["mov", "mp4", "m4v", "mkv", "avi", "webm", "mts", "braw", "r3d"],
        .installer: ["dmg", "iso", "pkg", "mpkg", "xip", "img", "ipsw", "sparseimage", "vmdk", "qcow2", "raw", "vdi"],
        .archive: ["zip", "tar", "gz", "tgz", "bz2", "xz", "7z", "rar", "zst"],
        .media: ["jpg", "jpeg", "png", "heic", "tif", "tiff", "psd", "cr2", "cr3", "nef", "arw", "dng",
                 "mp3", "wav", "aif", "aiff", "flac", "m4a", "caf"],
    ]

    package func matches(_ name: String) -> Bool {
        let ext = (name as NSString).pathExtension.lowercased()
        switch self {
        case .all: return true
        case .other: return !Self.extensions.values.contains { $0.contains(ext) }
        default: return Self.extensions[self]?.contains(ext) ?? false
        }
    }
}
