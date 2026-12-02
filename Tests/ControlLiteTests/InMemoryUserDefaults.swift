import Foundation

/// 线程安全的纯内存 `UserDefaults` 测试替身；
/// 完全拦截 `UserDefaults(suiteName:)` 写入，避免 `cfprefsd` 在宿主机 `~/Library/Preferences/` 留下测试 plist。
final class InMemoryUserDefaults: UserDefaults, @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [String: Any] = [:]
    private var writeCounts: [String: Int] = [:]

    init() {
        super.init(suiteName: nil)!
    }

    override init?(suiteName suitename: String?) {
        super.init(suiteName: nil)
    }

    func writeCount(forKey key: String) -> Int {
        lock.lock()
        defer { lock.unlock() }
        return writeCounts[key, default: 0]
    }

    override func object(forKey defaultName: String) -> Any? {
        lock.lock()
        defer { lock.unlock() }
        return storage[defaultName]
    }

    override func set(_ value: Any?, forKey defaultName: String) {
        lock.lock()
        writeCounts[defaultName, default: 0] += 1
        if let value {
            storage[defaultName] = value
        } else {
            storage.removeValue(forKey: defaultName)
        }
        lock.unlock()
    }

    override func set(_ value: Bool, forKey defaultName: String) {
        set(NSNumber(value: value), forKey: defaultName)
    }

    override func set(_ value: Int, forKey defaultName: String) {
        set(NSNumber(value: value), forKey: defaultName)
    }

    override func set(_ value: Float, forKey defaultName: String) {
        set(NSNumber(value: value), forKey: defaultName)
    }

    override func set(_ value: Double, forKey defaultName: String) {
        set(NSNumber(value: value), forKey: defaultName)
    }

    override func set(_ url: URL?, forKey defaultName: String) {
        set(url?.absoluteString, forKey: defaultName)
    }

    override func removeObject(forKey defaultName: String) {
        lock.lock()
        storage.removeValue(forKey: defaultName)
        lock.unlock()
    }

    override func string(forKey defaultName: String) -> String? {
        let value = object(forKey: defaultName)
        if let str = value as? String { return str }
        if let num = value as? NSNumber { return num.stringValue }
        return nil
    }

    override func array(forKey defaultName: String) -> [Any]? {
        object(forKey: defaultName) as? [Any]
    }

    override func dictionary(forKey defaultName: String) -> [String: Any]? {
        object(forKey: defaultName) as? [String: Any]
    }

    override func data(forKey defaultName: String) -> Data? {
        object(forKey: defaultName) as? Data
    }

    override func stringArray(forKey defaultName: String) -> [String]? {
        object(forKey: defaultName) as? [String]
    }

    override func integer(forKey defaultName: String) -> Int {
        let value = object(forKey: defaultName)
        if let n = value as? NSNumber { return n.intValue }
        if let s = value as? String, let i = Int(s) { return i }
        return 0
    }

    override func float(forKey defaultName: String) -> Float {
        let value = object(forKey: defaultName)
        if let n = value as? NSNumber { return n.floatValue }
        if let s = value as? String, let f = Float(s) { return f }
        return 0
    }

    override func double(forKey defaultName: String) -> Double {
        let value = object(forKey: defaultName)
        if let n = value as? NSNumber { return n.doubleValue }
        if let s = value as? String, let d = Double(s) { return d }
        return 0
    }

    override func bool(forKey defaultName: String) -> Bool {
        let value = object(forKey: defaultName)
        if let n = value as? NSNumber { return n.boolValue }
        if let s = value as? String {
            return ["YES", "TRUE", "1"].contains(s.uppercased())
        }
        return false
    }

    override func url(forKey defaultName: String) -> URL? {
        guard let str = string(forKey: defaultName) else { return nil }
        return URL(string: str)
    }

    override func dictionaryRepresentation() -> [String: Any] {
        lock.lock()
        defer { lock.unlock() }
        return storage
    }

    override func synchronize() -> Bool {
        true
    }
}
