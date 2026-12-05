import Darwin
import Foundation
import IOKit

enum PowerCommand {
    struct Output {
        let status: Int32
        let stdout: String
        let stderr: String
    }

    enum Failure: LocalizedError {
        case capture, timedOut

        var errorDescription: String? {
            switch self {
            case .capture: "无法读取电源命令结果"
            case .timedOut: "等待电源命令超时"
            }
        }
    }

    // Separate temporary files avoid a full stderr pipe blocking stdout and never
    // wait for a pipe EOF from an inherited descriptor after the child exits.
    static func run(_ path: String, _ arguments: [String], timeout: TimeInterval = 2) throws -> Output {
        let stdout = try captureFile()
        let stderr = try captureFile()
        defer { try? stdout.close(); try? stderr.close() }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        var environment = ProcessInfo.processInfo.environment
        environment["PATH"] = "/usr/bin:/bin:/usr/sbin:/sbin:/opt/homebrew/bin"
        environment["HOME"] = FileManager.default.homeDirectoryForCurrentUser.path
        environment["LC_ALL"] = "C"
        process.environment = environment
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = stdout
        process.standardError = stderr

        let exited = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in exited.signal() }
        try process.run()
        if exited.wait(timeout: .now() + timeout) == .timedOut {
            if process.isRunning { process.terminate() }
            if exited.wait(timeout: .now() + .milliseconds(250)) == .timedOut, process.isRunning {
                _ = Darwin.kill(process.processIdentifier, SIGKILL)
            }
            throw Failure.timedOut
        }
        return try Output(status: process.terminationStatus, stdout: read(stdout), stderr: read(stderr))
    }

    private static func captureFile() throws -> FileHandle {
        guard let file = tmpfile() else { throw Failure.capture }
        defer { fclose(file) }
        let descriptor = fcntl(fileno(file), F_DUPFD_CLOEXEC, 3)
        guard descriptor >= 0 else { throw Failure.capture }
        return FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
    }

    private static func read(_ file: FileHandle) throws -> String {
        let limit = 64 * 1024
        guard try file.seekToEnd() <= limit else { throw Failure.capture }
        try file.seek(toOffset: 0)
        let bytes = try file.read(upToCount: limit + 1) ?? Data()
        guard bytes.count <= limit, let text = String(data: bytes, encoding: .utf8) else {
            throw Failure.capture
        }
        return text
    }
}

enum SleepDisabledState: Equatable {
    case disabled, normal, unknown

    var reportValue: String {
        switch self {
        case .disabled: "1"
        case .normal: "0"
        case .unknown: "unknown"
        }
    }

    static func read(_ output: PowerCommand.Output, registryFlag: @autoclosure () -> Bool?) -> Self {
        guard output.status == 0, output.stderr.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !output.stdout.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return .unknown }
        let fields = output.stdout.split(whereSeparator: \.isNewline)
            .map { $0.split(whereSeparator: \.isWhitespace) }
            .filter { $0.first?.caseInsensitiveCompare("SleepDisabled") == .orderedSame }
        if fields.isEmpty {
            // Some systems omit the setting. Absence alone is not proof that
            // sleep is enabled; require an independent live read in that case.
            return registryFlag().map { $0 ? .disabled : .normal } ?? .unknown
        }
        guard fields.count == 1, fields[0].count == 2 else { return .unknown }
        switch fields[0][1] {
        case "0": return .normal
        case "1": return .disabled
        default: return .unknown
        }
    }

    static func registryFlag() -> Bool? {
        let root = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPMrootDomain"))
        guard root != 0 else { return nil }
        defer { IOObjectRelease(root) }
        guard let value = IORegistryEntryCreateCFProperty(root, "SleepDisabled" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue(),
              CFGetTypeID(value) == CFBooleanGetTypeID() else { return nil }
        return (value as! NSNumber).boolValue
    }
}
