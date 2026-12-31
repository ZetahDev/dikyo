import Darwin
import Foundation

/// The GUI has a single owner per application-support directory. The lock is held for
/// the lifetime of the process; never unlink it (another process could own its inode).
final class AppInstanceLock {
    private let fd: Int32

    init?(directory: URL = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("Dikyo", isDirectory: true)) {
        do { try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true) }
        catch { return nil }
        let file = directory.appendingPathComponent("application.lock")
        let descriptor = open(file.path, O_CREAT | O_RDWR | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK, S_IRUSR | S_IWUSR)
        guard descriptor >= 0 else { return nil }
        var info = stat()
        guard fstat(descriptor, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG,
              flock(descriptor, LOCK_EX | LOCK_NB) == 0 else {
            close(descriptor); return nil
        }
        fd = descriptor
    }

    deinit { close(fd) }
}
