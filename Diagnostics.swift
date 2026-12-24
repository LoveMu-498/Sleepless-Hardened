import Foundation
import CoreGraphics
import MachO

/// All encoding and file I/O run on one private queue. Never log arbitrary input or error text.
final class EventLog: @unchecked Sendable {
    static let shared = EventLog(directory: FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Logs/Sleepless Hardened"))
    @TaskLocal static var operation: String?
    private let queue = DispatchQueue(label: "Sleepless.events", qos: .utility)
    private let directory: URL
    private let limit: Int
    private let session = UUID().uuidString
    private var reportedFailure = false

    init(directory: URL, limit: Int = 2 * 1024 * 1024) {
        self.directory = directory
        self.limit = limit
    }

    func record(_ event: String, _ fields: [String: String] = [:]) {
        let time = Date().timeIntervalSince1970
        let uptime = ProcessInfo.processInfo.systemUptime
        let operation = Self.operation
        queue.async {
            var row: [String: Any] = ["event": event, "time": time, "uptime": uptime,
                                      "session": self.session, "pid": getpid(), "fields": fields]
            row["operation"] = operation
            do {
                var data = try JSONSerialization.data(withJSONObject: row)
                data.append(10)
                try self.append(data)
            } catch {
                if !self.reportedFailure { NSLog("Sleepless: diagnostic log unavailable") }
                self.reportedFailure = true
            }
        }
    }

    private func append(_ data: Data) throws {
        guard data.count <= limit else { return }
        let fm = FileManager.default
        try fm.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let files = ["events.jsonl", "events.1.jsonl", "events.2.jsonl"].map { directory.appendingPathComponent($0) }
        if fm.fileExists(atPath: files[0].path),
           (try files[0].resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0) + data.count > limit {
            if fm.fileExists(atPath: files[2].path) { try fm.removeItem(at: files[2]) }
            if fm.fileExists(atPath: files[1].path) { try fm.moveItem(at: files[1], to: files[2]) }
            try fm.moveItem(at: files[0], to: files[1])
        }
        let fd = open(files[0].path, O_WRONLY | O_APPEND | O_CREAT | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw POSIXError(.EIO) }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        try file.write(contentsOf: data)
        try file.close()
    }

    func drain() { queue.sync {} }

    static var build: String {
        guard let header = _dyld_get_image_header(0) else { return "unknown" }
        var cursor = UnsafeRawPointer(header).advanced(by: MemoryLayout<mach_header_64>.size)
        for _ in 0..<header.pointee.ncmds {
            let command = cursor.load(as: load_command.self)
            if command.cmd == LC_UUID { return UUID(uuid: cursor.load(as: uuid_command.self).uuid).uuidString }
            cursor = cursor.advanced(by: Int(command.cmdsize))
        }
        return "unknown"
    }

    // A stalled display server must not hold up file writes or the event loop.
    private let snapshots = DispatchQueue(label: "Sleepless.displays", qos: .utility)
    func displays(_ cause: String) {
        let requested = Date().timeIntervalSince1970
        snapshots.async {
            var ids = [CGDirectDisplayID](repeating: 0, count: 32)
            var count: UInt32 = 0
            let result = CGGetOnlineDisplayList(UInt32(ids.count), &ids, &count)
            var values = ["cause": cause, "requested": String(requested), "result": String(result.rawValue)]
            if result == .success {
                values["count"] = String(count)
                for (i, id) in ids.prefix(Int(count)).enumerated() {
                    let mode = CGDisplayCopyDisplayMode(id)
                    let size = mode.map { "\($0.pixelWidth)x\($0.pixelHeight)" } ?? "unknown"
                    let hz = mode.flatMap { $0.refreshRate > 0 ? String($0.refreshRate) : nil } ?? "unknown"
                    values["display\(i)"] = "builtin=\(CGDisplayIsBuiltin(id)) active=\(CGDisplayIsActive(id)) asleep=\(CGDisplayIsAsleep(id)) mirror=\(CGDisplayIsInMirrorSet(id)) pixels=\(size) Hz=\(hz)"
                }
            }
            self.record("display.snapshot", values)
        }
    }
}
