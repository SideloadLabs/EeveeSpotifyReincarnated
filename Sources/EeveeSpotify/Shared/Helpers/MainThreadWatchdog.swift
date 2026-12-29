import Foundation
import MachO

final class MainThreadWatchdog {
    static let shared = MainThreadWatchdog()

    private let queue = DispatchQueue(label: "eevee.watchdog", qos: .userInitiated)
    private var timer: DispatchSourceTimer?
    private var mainThread: thread_act_t = 0
    private var lastAnswer = CFAbsoluteTimeGetCurrent()
    private var pingPending = false
    private var reports = 0

    func start() {
        dispatchPrecondition(condition: .onQueue(.main))
        guard timer == nil else { return }
        mainThread = mach_thread_self()
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + 2, repeating: 1)
        timer.setEventHandler { [weak self] in self?.check() }
        timer.resume()
        self.timer = timer
    }

    private func check() {
        let now = CFAbsoluteTimeGetCurrent()
        if !pingPending {
            pingPending = true
            lastAnswer = now
            reports = 0
            DispatchQueue.main.async {
                self.queue.async { self.pingPending = false }
            }
            return
        }
        let stuck = now - lastAnswer
        if (stuck > 3 && reports == 0) || (stuck > 8 && reports == 1) {
            reports += 1
            writeDebugLog("[Watchdog] main thread stuck for \(Int(stuck)) s\n\(backtrace())")
        }
    }

    private func backtrace() -> String {
        var addresses = [UInt](repeating: 0, count: 48)
        var count = 0
        guard thread_suspend(mainThread) == KERN_SUCCESS else { return "could not suspend" }
        var state = arm_thread_state64_t()
        var size = mach_msg_type_number_t(MemoryLayout<arm_thread_state64_t>.size / MemoryLayout<UInt32>.size)
        let result = withUnsafeMutablePointer(to: &state) { pointer in
            pointer.withMemoryRebound(to: natural_t.self, capacity: Int(size)) {
                thread_get_state(mainThread, thread_state_flavor_t(6), $0, &size)
            }
        }
        if result == KERN_SUCCESS {
            addresses[0] = UInt(state.__pc)
            addresses[1] = UInt(state.__lr)
            count = 2
            var frame = UInt(state.__fp)
            var pair: (UInt, UInt) = (0, 0)
            while frame != 0, count < addresses.count {
                var copied: vm_size_t = 0
                let read = withUnsafeMutableBytes(of: &pair) {
                    vm_read_overwrite(mach_task_self_, vm_address_t(frame), 16, vm_address_t(UInt(bitPattern: $0.baseAddress)), &copied)
                }
                guard read == KERN_SUCCESS, pair.0 > frame || pair.0 == 0 else { break }
                addresses[count] = pair.1
                count += 1
                frame = pair.0
            }
        }
        thread_resume(mainThread)

        return addresses.prefix(count).enumerated().map { index, raw in
            let address = raw & 0x0000_000F_FFFF_FFFF
            var info = Dl_info()
            guard let pointer = UnsafeRawPointer(bitPattern: address), dladdr(pointer, &info) != 0,
                  let path = info.dli_fname else {
                return "  \(index) 0x\(String(address, radix: 16))"
            }
            let image = (String(cString: path) as NSString).lastPathComponent
            let base = UInt(bitPattern: info.dli_fbase)
            let symbol = info.dli_sname.map { String(cString: $0) } ?? "?"
            return "  \(index) \(image) +0x\(String(address - base, radix: 16)) \(symbol)"
        }.joined(separator: "\n")
    }
}
