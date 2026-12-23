import Foundation

typealias JSON = [String: Any]

/// A refusal of the engine's, in its own words.
struct APIError: LocalizedError {
    let code: String
    let message: String
    var errorDescription: String? { message }
    var cancelled: Bool { code == "cancelled" }
}

extension Dictionary where Key == String, Value == Any {
    func str(_ key: String) -> String { self[key] as? String ?? "" }
    func num(_ key: String, _ fallback: Double = 0) -> Double {
        guard let value = (self[key] as? NSNumber)?.doubleValue, value.isFinite else { return fallback }
        return value
    }
    func int(_ key: String, _ fallback: Int = 0) -> Int { (self[key] as? NSNumber)?.intValue ?? fallback }
    func flag(_ key: String, _ fallback: Bool = false) -> Bool { (self[key] as? NSNumber)?.boolValue ?? fallback }
    func obj(_ key: String) -> JSON? { self[key] as? JSON }
    func list(_ key: String) -> [JSON] { self[key] as? [JSON] ?? [] }
    func with(_ key: String, _ value: Any) -> JSON {
        var out = self
        out[key] = value
        return out
    }

    var text: String {
        guard JSONSerialization.isValidJSONObject(self),
              let data = try? JSONSerialization.data(withJSONObject: self) else { return "{}" }
        return String(decoding: data, as: UTF8.self)
    }
}

func parseJSON(_ text: String) -> Any? {
    try? JSONSerialization.jsonObject(with: Data(text.utf8), options: [.fragmentsAllowed])
}
