import AppKit
import Darwin
import IOKit
import SwiftUI

// MARK: - Uygulama başına kaynak kullanımı (Ayarlar › Etkinlik)

struct AppLoad: Identifiable, Equatable {
    var id: String
    var name: String
    /// Uygulama paketinin yolu (simge için); sistem süreçlerinde nil.
    var bundlePath: String?
    /// Tek çekirdeğin yüzdesi olarak; çok çekirdek kullanan uygulamada 100'ü aşabilir.
    var cpu: Double = 0
    /// Ekran kartı zamanının yüzdesi.
    var gpu: Double = 0
    /// Bayt.
    var memory: Double = 0
    var processes = 0
}

final class ActivityService: ObservableObject {
    static let shared = ActivityService()

    @Published var apps: [AppLoad] = []
    /// Tüm Mac: işlemci (bütün çekirdeklerin yüzdesi), ekran kartı yüzdesi, kullanılan ve toplam bellek.
    @Published var totalCPU: Double = 0
    @Published var totalGPU: Double?
    @Published var memUsed: Double = 0
    let memTotal = Double(ProcessInfo.processInfo.physicalMemory)
    @Published var ready = false

    private var timer: Timer?
    private var watchers = 0
    private let queue = DispatchQueue(label: "ada.activity", qos: .utility)
    private var lastGPU: [Int32: UInt64] = [:]
    private var lastGPUTime: UInt64 = 0
    private var sampling = false

    /// Yalnızca sayfa açıkken ölçüm yapılır.
    func start() {
        watchers += 1
        guard timer == nil else { return }
        sample()
        let t = Timer(timeInterval: 3, repeats: true) { [weak self] _ in self?.sample() }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    func stop() {
        watchers = max(0, watchers - 1)
        guard watchers == 0 else { return }
        timer?.invalidate()
        timer = nil
        ready = false
        queue.async { self.lastGPU = [:]; self.lastGPUTime = 0 }
    }

    private func sample() {
        guard !sampling else { return }
        sampling = true
        queue.async {
            let result = self.measure()
            DispatchQueue.main.async {
                self.sampling = false
                guard self.timer != nil else { return }
                self.apps = result.apps
                self.totalCPU = result.cpu
                self.totalGPU = result.gpu
                self.memUsed = result.mem
                self.ready = true
            }
        }
    }

    // MARK: Ölçüm

    private struct Proc {
        var pid: Int32
        var cpu: Double
        var rss: Double
        var path: String
    }

    private func measure() -> (apps: [AppLoad], cpu: Double, gpu: Double?, mem: Double) {
        let procs = Self.processes()
        let gpuByPid = gpuUsage()
        var groups: [String: AppLoad] = [:]
        var cpuSum = 0.0
        for p in procs {
            let (key, name, bundle) = Self.group(for: p.path)
            var g = groups[key] ?? AppLoad(id: key, name: name, bundlePath: bundle)
            g.cpu += p.cpu
            g.memory += Self.footprint(p.pid) ?? p.rss
            g.gpu += gpuByPid[p.pid] ?? 0
            g.processes += 1
            groups[key] = g
            cpuSum += p.cpu
        }
        let cores = Double(max(1, ProcessInfo.processInfo.activeProcessorCount))
        return (Array(groups.values), min(100, cpuSum / cores), Self.deviceGPU(), Self.usedMemory())
    }

    /// `ps` çıktısından tüm süreçler: pid, işlemci yüzdesi, bellek (KB) ve çalıştırılan dosyanın yolu.
    private static func processes() -> [Proc] {
        let out = Shell.run("/bin/ps", ["-Axo", "pid=,pcpu=,rss=,comm="], timeout: 5).out
        var list: [Proc] = []
        for line in out.split(separator: "\n") {
            let parts = line.split(separator: " ", maxSplits: 3, omittingEmptySubsequences: true)
            guard parts.count == 4, let pid = Int32(parts[0]) else { continue }
            // Bazı dil ayarlarında ondalık ayırıcı virgüldür.
            let cpu = Double(parts[1].replacingOccurrences(of: ",", with: ".")) ?? 0
            let rss = (Double(parts[2]) ?? 0) * 1024
            list.append(Proc(pid: pid, cpu: cpu, rss: rss, path: String(parts[3])))
        }
        return list
    }

    /// Yardımcı süreçler ana uygulamanın altında toplanır (ör. tarayıcının sekme süreçleri).
    private static func group(for path: String) -> (key: String, name: String, bundle: String?) {
        if let r = path.range(of: ".app/") {
            let bundle = String(path[..<r.lowerBound]) + ".app"
            let name = ((bundle as NSString).lastPathComponent as NSString).deletingPathExtension
            return (bundle, name, bundle)
        }
        let name = (path as NSString).lastPathComponent
        return (name, name, nil)
    }

    /// Etkinlik Monitörü'nün gösterdiği "bellek" değeri; erişilemeyen (sistem) süreçlerde nil.
    private static func footprint(_ pid: Int32) -> Double? {
        var info = rusage_info_v4()
        let ok = withUnsafeMutablePointer(to: &info) { p in
            p.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V4, $0) }
        }
        guard ok == 0, info.ri_phys_footprint > 0 else { return nil }
        return Double(info.ri_phys_footprint)
    }

    private static func usedMemory() -> Double {
        var stats = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64>.size / MemoryLayout<integer_t>.size)
        let kr = withUnsafeMutablePointer(to: &stats) { p in
            p.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &count)
            }
        }
        guard kr == KERN_SUCCESS else { return 0 }
        let pages = Double(stats.active_count) + Double(stats.wire_count) + Double(stats.compressor_page_count)
        return pages * Double(vm_kernel_page_size)
    }

    // MARK: Ekran kartı

    private static func accelerators() -> [io_service_t] {
        var it: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOAccelerator"), &it) == KERN_SUCCESS else { return [] }
        defer { IOObjectRelease(it) }
        var list: [io_service_t] = []
        while case let s = IOIteratorNext(it), s != 0 { list.append(s) }
        return list
    }

    /// Ekran kartının toplam doluluk yüzdesi; okunamıyorsa nil.
    private static func deviceGPU() -> Double? {
        var best: Double?
        for a in accelerators() {
            defer { IOObjectRelease(a) }
            guard let stats = IORegistryEntryCreateCFProperty(a, "PerformanceStatistics" as CFString, kCFAllocatorDefault, 0)?
                .takeRetainedValue() as? [String: Any],
                  let u = stats["Device Utilization %"] as? NSNumber else { continue }
            best = max(best ?? 0, u.doubleValue)
        }
        return best
    }

    /// Süreç başına ekran kartı kullanımı (%): sürücünün tuttuğu birikmiş GPU süresinin iki ölçüm arasındaki farkı.
    private func gpuUsage() -> [Int32: Double] {
        var totals: [Int32: UInt64] = [:]
        for a in Self.accelerators() {
            defer { IOObjectRelease(a) }
            var it: io_iterator_t = 0
            guard IORegistryEntryGetChildIterator(a, kIOServicePlane, &it) == KERN_SUCCESS else { continue }
            defer { IOObjectRelease(it) }
            while case let c = IOIteratorNext(it), c != 0 {
                defer { IOObjectRelease(c) }
                guard let creator = IORegistryEntryCreateCFProperty(c, "IOUserClientCreator" as CFString, kCFAllocatorDefault, 0)?
                    .takeRetainedValue() as? String,
                      let usage = IORegistryEntryCreateCFProperty(c, "AppUsage" as CFString, kCFAllocatorDefault, 0)?
                    .takeRetainedValue() as? [[String: Any]] else { continue }
                // "pid 418, WindowServer"
                let digits = creator.dropFirst(4).prefix { $0.isNumber }
                guard creator.hasPrefix("pid "), let pid = Int32(digits) else { continue }
                var ns: UInt64 = 0
                for u in usage { ns &+= (u["accumulatedGPUTime"] as? NSNumber)?.uint64Value ?? 0 }
                totals[pid, default: 0] &+= ns
            }
        }
        let now = DispatchTime.now().uptimeNanoseconds
        defer { lastGPU = totals; lastGPUTime = now }
        guard lastGPUTime > 0, now > lastGPUTime else { return [:] }
        let elapsed = Double(now - lastGPUTime)
        var result: [Int32: Double] = [:]
        for (pid, total) in totals {
            guard let before = lastGPU[pid], total > before else { continue }
            result[pid] = min(100, Double(total - before) / elapsed * 100)
        }
        return result
    }
}

// MARK: - Ayarlar sayfası

struct ActivitySettings: View {
    enum Sort: String, CaseIterable, Identifiable {
        case cpu, gpu, memory
        var id: String { rawValue }
        var title: String {
            switch self {
            case .cpu: return L("İşlemci")
            case .gpu: return L("Ekran kartı")
            case .memory: return L("Bellek")
            }
        }
    }

    @ObservedObject var activity = ActivityService.shared
    @State private var sort: Sort = .cpu

    private var sorted: [AppLoad] {
        let list = activity.apps.sorted {
            switch sort {
            case .cpu: return $0.cpu > $1.cpu
            case .gpu: return ($0.gpu, $0.cpu) > ($1.gpu, $1.cpu)
            case .memory: return $0.memory > $1.memory
            }
        }
        return Array(list.prefix(12))
    }

    private func bytes(_ b: Double) -> String {
        b >= 1_073_741_824 ? String(format: "%.1f GB", b / 1_073_741_824) : String(format: "%.0f MB", b / 1_048_576)
    }

    var body: some View {
        Form {
            Section {
                HStack(spacing: 0) {
                    total(L("İşlemci"), String(format: "%%%.0f", activity.totalCPU), "cpu", .blue)
                    Divider()
                    total(L("Ekran kartı"), activity.totalGPU.map { String(format: "%%%.0f", $0) } ?? "—", "display", .pink)
                    Divider()
                    total(L("Bellek"), "\(bytes(activity.memUsed)) / \(bytes(activity.memTotal))", "memorychip", .green)
                }
                .padding(.vertical, 4)
            }

            Section {
                if !activity.ready {
                    HStack { Spacer(); ProgressView().controlSize(.small); Spacer() }.padding(.vertical, 8)
                } else {
                    HStack(spacing: 0) {
                        Text(L("Uygulama")).frame(maxWidth: .infinity, alignment: .leading)
                        header(.cpu); header(.gpu); header(.memory)
                    }
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    ForEach(sorted) { app in
                        HStack(spacing: 0) {
                            HStack(spacing: 8) {
                                icon(app).frame(width: 20, height: 20)
                                Text(app.name).lineLimit(1)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            value(String(format: "%%%.1f", app.cpu), active: sort == .cpu)
                            value(app.gpu >= 0.05 ? String(format: "%%%.1f", app.gpu) : "—", active: sort == .gpu)
                            value(bytes(app.memory), active: sort == .memory)
                        }
                    }
                }
            } header: {
                HStack {
                    Text(L("En çok kaynak kullananlar"))
                    Spacer()
                    Picker("", selection: $sort) {
                        ForEach(Sort.allCases) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .fixedSize()
                }
            } footer: {
                Text(L("Üç saniyede bir yenilenir. Yardımcı süreçler ana uygulamanın altında toplanır. İşlemci değeri tek çekirdeğin yüzdesidir; birden çok çekirdek kullanan uygulamada %100'ü aşabilir. Uygulama başına ekran kartı değeri yalnızca Apple çipli Mac'lerde okunur."))
            }
        }
        .formStyle(.grouped)
        .animation(.easeInOut(duration: 0.25), value: sorted.map(\.id))
        .onAppear { activity.start() }
        .onDisappear { activity.stop() }
    }

    private func total(_ title: String, _ value: String, _ symbol: String, _ tint: Color) -> some View {
        HStack(spacing: 10) {
            Image(systemName: symbol)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 32, height: 32)
                .background(tint.gradient, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            VStack(alignment: .leading, spacing: 0) {
                Text(value).font(.system(size: 15, weight: .semibold, design: .rounded)).monospacedDigit()
                    .lineLimit(1).minimumScaleFactor(0.7)
                Text(title).font(.caption).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 8)
        .frame(maxWidth: .infinity)
    }

    private func header(_ s: Sort) -> some View {
        Text(s.title)
            .foregroundStyle(sort == s ? Color.primary : Color.secondary)
            .frame(width: 92, alignment: .trailing)
    }

    private func value(_ text: String, active: Bool) -> some View {
        Text(text)
            .monospacedDigit()
            .foregroundStyle(active ? Color.primary : Color.secondary)
            .fontWeight(active ? .medium : .regular)
            .frame(width: 92, alignment: .trailing)
    }

    @ViewBuilder private func icon(_ app: AppLoad) -> some View {
        if let path = app.bundlePath {
            Image(nsImage: NSWorkspace.shared.icon(forFile: path)).resizable()
        } else {
            Image(systemName: "gearshape.2.fill").foregroundStyle(.secondary)
        }
    }
}
