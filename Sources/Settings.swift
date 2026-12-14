import Foundation

/// What a movement follows.
enum Source: String, CaseIterable {
    case cpu, gpu, compute, memory, higher, steady

    var title: String {
        switch self {
        case .cpu: return "CPU"
        case .gpu: return "GPU"
        case .compute: return "CPU and GPU Combined"
        case .memory: return "Memory"
        case .higher: return "Higher of CPU and Memory"
        case .steady: return "Nothing (Steady)"
        }
    }
}

enum Response: String, CaseIterable {
    case direct, inverse

    var title: String {
        switch self {
        case .direct: return "Directly: More Load, More Movement"
        case .inverse: return "Inversely: More Load, Less Movement"
        }
    }
}

/// How one movement, the wave's speed or its height, follows the load.
struct Drive: Equatable {
    var source: Source
    var response: Response

    /// 0 is the calmest the movement gets, 1 the strongest.
    func intensity(for load: Load) -> Double {
        let value: Double
        switch source {
        case .cpu: value = load.cpu
        case .gpu: value = load.gpu ?? 0
        case .compute: value = load.compute
        case .memory: value = load.memory
        case .higher: value = max(load.cpu, load.memory)
        case .steady: return 0.5
        }
        let clamped = min(max(value, 0), 1)
        return response == .direct ? clamped : 1 - clamped
    }
}

/// The user's choices, kept in UserDefaults.
final class Settings {
    private let defaults: UserDefaults
    init(defaults: UserDefaults = .standard) { self.defaults = defaults }

    var speed: Drive {
        get { drive("speed", fallback: Drive(source: .memory, response: .direct)) }
        set { store(newValue, "speed") }
    }

    var height: Drive {
        get { drive("height", fallback: Drive(source: .compute, response: .direct)) }
        set { store(newValue, "height") }
    }

    var showsPercentages: Bool {
        get { defaults.bool(forKey: "showsPercentages") }
        set { defaults.set(newValue, forKey: "showsPercentages") }
    }

    private func drive(_ key: String, fallback: Drive) -> Drive {
        Drive(
            source: defaults.string(forKey: key + "Source").flatMap(Source.init) ?? fallback.source,
            response: defaults.string(forKey: key + "Response").flatMap(Response.init) ?? fallback.response)
    }

    private func store(_ drive: Drive, _ key: String) {
        defaults.set(drive.source.rawValue, forKey: key + "Source")
        defaults.set(drive.response.rawValue, forKey: key + "Response")
    }
}
