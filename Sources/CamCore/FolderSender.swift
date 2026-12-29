import Darwin
import Foundation

/// Saves pictures as files. It never overwrites, and never writes outside the chosen folder.
public struct FolderSender: Sending {
    public init() {}

    enum Failure: Error, Equatable {
        case missing, full, notWritable, outside, broken

        var outcome: SendOutcome {
            switch self {
            // An unplugged disk can come back, and a full one can be cleared.
            case .missing: .retry(reason: "The folder is missing", after: nil)
            case .full: .retry(reason: "The disk is full", after: nil)
            case .notWritable: .retry(reason: "Can't write to the folder", after: nil)
            case .broken: .retry(reason: "Can't save the file", after: nil)
            case .outside: .failed(reason: "The file would leave the folder")
            }
        }

        init(_ code: Int32) {
            self = switch code {
            case ENOSPC, EDQUOT: .full
            case EACCES, EPERM, EROFS: .notWritable
            case ENOENT, ENOTDIR, ENXIO, ENODEV: .missing
            default: .broken
            }
        }
    }

    public func send(_ parcel: Parcel, image: Data, to destination: Destination) async -> SendOutcome {
        guard let template = try? Template(destination.fileName) else { return .failed(reason: "A placeholder isn't valid") }
        let path = destination.fileName.isEmpty ? [parcel.plainName] : template.path(parcel.known, parcel.format)
        let root = destination.folder
        do {
            return .saved(try await blocking { try Self.save(image, as: path, in: root) })
        } catch {
            return (error as? Failure ?? .broken).outcome
        }
    }

    /// Returns the path inside the folder that was used.
    static func save(_ data: Data, as path: [String], in root: String) throws -> String {
        // The folder itself is never made: on an unplugged disk that would fill /Volumes instead.
        guard let home = realPath(root), isFolder(home) else { throw Failure.missing }
        var folder = home
        for part in path.dropLast() {
            folder += "/" + part
            if mkdir(folder, 0o777) != 0, errno != EEXIST { throw Failure(errno) }
            // A link inside the folder can point anywhere.
            guard let real = realPath(folder), real == home || real.hasPrefix(home == "/" ? "/" : home + "/") else { throw Failure.outside }
            guard isFolder(real) else { throw Failure.broken }
            folder = real
        }

        let temporary = "\(folder)/.camtoapi-\(UUID().uuidString)"
        let fd = open(temporary, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0o666)
        guard fd >= 0 else { throw Failure(errno) }
        defer { unlink(temporary) }
        do {
            defer { close(fd) }
            try write(data, to: fd)
            guard fsync(fd) == 0 else { throw Failure(errno) }
        }

        let name = path.last! as NSString, stem = name.deletingPathExtension, ending = name.pathExtension
        for n in 1...100_000 {
            let candidate = n == 1 ? path.last! : "\(stem)-\(n).\(ending)"
            if try claim(temporary, "\(folder)/\(candidate)", data) { return (path.dropLast() + [candidate]).joined(separator: "/") }
        }
        throw Failure.broken
    }

    /// Gives the finished file its name, or returns false when the name is taken.
    private static func claim(_ temporary: String, _ target: String, _ data: Data) throws -> Bool {
        if renamex_np(temporary, target, UInt32(RENAME_EXCL)) == 0 { return true }
        if errno == EEXIST { return false }
        guard errno == ENOTSUP || errno == EINVAL else { throw Failure(errno) }
        // Some network and USB disks can't do that in one step. Creating the file fails when it exists, so nothing is overwritten.
        let fd = open(target, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0o666)
        if fd < 0 {
            if errno == EEXIST { return false }
            throw Failure(errno)
        }
        do {
            defer { close(fd) }
            try write(data, to: fd)
        } catch {
            unlink(target)
            throw error
        }
        return true
    }

    private static func write(_ data: Data, to fd: Int32) throws {
        try data.withUnsafeBytes { raw in
            var done = 0
            while done < raw.count {
                let n = Darwin.write(fd, raw.baseAddress! + done, raw.count - done)
                if n < 0, errno == EINTR { continue }
                guard n > 0 else { throw Failure(errno) }
                done += n
            }
        }
    }

    private static func realPath(_ path: String) -> String? {
        guard let p = realpath(path, nil) else { return nil }
        defer { free(p) }
        return String(cString: p)
    }

    private static func isFolder(_ path: String) -> Bool {
        var info = stat()
        return stat(path, &info) == 0 && info.st_mode & S_IFMT == S_IFDIR
    }
}
