import Foundation
import AppKit
import DiskArbitration

public enum DiskEjectResult: Equatable, Sendable {
    case success
    case busy(processName: String)
    case failed(message: String)
}

/// Safely unmounts all volumes on a physical external disk (`kDADiskUnmountOptionWhole`) and then ejects it:
/// - Safely retains `DASession` until C callbacks finish (tearing down in `deinit`, never leaking `Unmanaged` on timeout)
/// - Treats `kDAReturnUnsupported` on `DADiskEject` for PCIe/Thunderbolt NVMe enclosures as `.success` after clean unmount
/// - Uses non-blocking asynchronous `lsof` pipe reading to prevent pipe buffer deadlocks when identifying busy processes
public final class DiskEjector {

    private final class CallbackBox {
        let session: DASession
        let mountPath: String?
        private let onComplete: (DiskEjectResult) -> Void
        private var finished = false

        init(session: DASession, mountPath: String?, onComplete: @escaping (DiskEjectResult) -> Void) {
            self.session = session
            self.mountPath = mountPath
            self.onComplete = onComplete
        }

        func finish(_ result: DiskEjectResult) {
            guard !finished else { return }
            finished = true
            onComplete(result)
        }

        deinit {
            // Only unschedule the DASession after all pending C callbacks have released their retained reference
            DASessionSetDispatchQueue(session, nil)
        }
    }

    public init() {}

    public func ejectPhysicalDisk(bsdName: String, mountPath: String? = nil, completion: @escaping (DiskEjectResult) -> Void) {
        let queue = DispatchQueue(label: "com.disktracker.eject.\(bsdName)")
        guard let session = DASessionCreate(kCFAllocatorDefault) else {
            DispatchQueue.main.async { completion(.failed(message: "无法创建 DiskArbitration 会话")) }
            return
        }
        DASessionSetDispatchQueue(session, queue)

        guard let disk = DADiskCreateFromBSDName(kCFAllocatorDefault, session, bsdName) else {
            DASessionSetDispatchQueue(session, nil)
            DispatchQueue.main.async { completion(.failed(message: "未找到目标磁盘 \(bsdName)")) }
            return
        }

        let box = CallbackBox(session: session, mountPath: mountPath) { result in
            DispatchQueue.main.async { completion(result) }
        }

        // 10s UI timeout: notifies caller without tearing down DASession so pending C callbacks still clean up safely
        queue.asyncAfter(deadline: .now() + 10.0) { [weak box] in
            box?.finish(.failed(message: "推出超时，请检查是否有文件正在读写"))
        }

        let context = Unmanaged.passRetained(box).toOpaque()
        DADiskUnmount(
            disk,
            DADiskUnmountOptions(kDADiskUnmountOptionWhole),
            { disk, dissenter, ctx in
                guard let ctx = ctx else { return }
                let box = Unmanaged<CallbackBox>.fromOpaque(ctx).takeRetainedValue()

                if let dissenter = dissenter {
                    let result = DiskEjector.interpretDissenter(dissenter, mountPath: box.mountPath)
                    box.finish(result)
                    return
                }

                // Check if media is actually ejectable; PCIe/TB4 NVMe enclosures often report non-ejectable after clean unmount
                if let desc = DADiskCopyDescription(disk) as? [String: Any],
                   let ejectable = desc[kDADiskDescriptionMediaEjectableKey as String] as? Bool,
                   !ejectable {
                    box.finish(.success)
                    return
                }

                let ejectCtx = Unmanaged.passRetained(box).toOpaque()
                DADiskEject(
                    disk,
                    DADiskEjectOptions(kDADiskEjectOptionDefault),
                    { _, ejectDissenter, eCtx in
                        guard let eCtx = eCtx else { return }
                        let eBox = Unmanaged<CallbackBox>.fromOpaque(eCtx).takeRetainedValue()
                        if let ejectDissenter = ejectDissenter {
                            let status = DADissenterGetStatus(ejectDissenter)
                            // Treat kDAReturnUnsupported on eject after full unmount as success (Thunderbolt/USB4 bridges)
                            if status == kDAReturnUnsupported {
                                eBox.finish(.success)
                            } else {
                                eBox.finish(DiskEjector.interpretDissenter(ejectDissenter, mountPath: eBox.mountPath))
                            }
                        } else {
                            eBox.finish(.success)
                        }
                    },
                    ejectCtx
                )
            },
            context
        )
    }

    private static func interpretDissenter(_ dissenter: DADissenter, mountPath: String?) -> DiskEjectResult {
        let status = DADissenterGetStatus(dissenter)
        let statusStr = DADissenterGetStatusString(dissenter) as String?

        if status == kDAReturnBusy || status == kDAReturnExclusiveAccess {
            if let procName = detectBusyProcessName(mountPath: mountPath) {
                return .busy(processName: procName)
            }
            if let s = statusStr, !s.isEmpty {
                return .busy(processName: s)
            }
            return .busy(processName: "某个正在读写该磁盘的进程")
        }
        if let str = statusStr, !str.isEmpty {
            return .failed(message: str)
        }
        return .failed(message: "系统拒绝推出（错误码 \(status)）")
    }

    /// Non-blocking async pipe reader for `/usr/sbin/lsof` (avoids pipe buffer deadlocks; caps read at 32 KB & 1.5s).
    private static func detectBusyProcessName(mountPath: String?) -> String? {
        guard let mountPath, !mountPath.isEmpty else { return nil }
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/sbin/lsof")
        proc.arguments = ["-Fc", "-n", "-P", "--", mountPath]

        let pipe = Pipe()
        proc.standardOutput = pipe
        proc.standardError = FileHandle.nullDevice

        let lock = NSLock()
        var accumulated = Data()
        var foundProcess: String?
        let doneSem = DispatchSemaphore(value: 0)
        var signaled = false

        func signalOnce() {
            lock.lock()
            let shouldSignal = !signaled
            signaled = true
            lock.unlock()
            if shouldSignal { doneSem.signal() }
        }

        let reader = pipe.fileHandleForReading
        reader.readabilityHandler = { handle in
            let chunk = handle.availableData
            if chunk.isEmpty {
                handle.readabilityHandler = nil
                signalOnce()
                return
            }

            var shouldStop = false
            lock.lock()
            accumulated.append(chunk)
            if let str = String(data: accumulated, encoding: .utf8) {
                for line in str.split(separator: "\n") where line.hasPrefix("c") {
                    let cmd = String(line.dropFirst()).trimmingCharacters(in: .whitespacesAndNewlines)
                    if !cmd.isEmpty && cmd != "mds" && cmd != "mds_stores" && cmd != "fseventsd" {
                        foundProcess = cmd
                        shouldStop = true
                        break
                    }
                }
            }
            if accumulated.count >= 32_768 {
                shouldStop = true
            }
            lock.unlock()

            if shouldStop {
                handle.readabilityHandler = nil
                if proc.isRunning { proc.terminate() }
                signalOnce()
            }
        }

        proc.terminationHandler = { _ in
            signalOnce()
        }

        do {
            try proc.run()
        } catch {
            reader.readabilityHandler = nil
            return nil
        }

        _ = doneSem.wait(timeout: .now() + 1.5)
        reader.readabilityHandler = nil
        if proc.isRunning {
            proc.terminate()
        }
        try? reader.close()

        lock.lock()
        let result = foundProcess
        lock.unlock()
        return result
    }
}
