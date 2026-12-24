import Foundation

/// ccusage 內建價格缺少的模型，用 LiteLLM 公開價格表補上。唯一的對外連線，每天最多一次。
struct Pricing: Sendable {
    static let source = URL(string: "https://raw.githubusercontent.com/BerriAI/litellm/main/model_prices_and_context_window.json")!
    let directory: URL
    var configURL: URL { directory.appending(path: "ccusage.json") }
    private var tableURL: URL { directory.appending(path: "litellm.json") }

    typealias Override = [String: Double]

    static func bareName(_ model: String) -> String {
        var name = model
        if name.hasPrefix("["), let end = name.range(of: "] ") { name = String(name[end.upperBound...]) }
        return name.split(separator: "/").last.map(String.init) ?? name
    }

    static func overrides(for models: Set<String>, table: [String: Any]) -> [String: Override] {
        let keys = ["input_cost_per_token": "inputCostPerToken",
                    "output_cost_per_token": "outputCostPerToken",
                    "cache_creation_input_token_cost": "cacheCreationInputTokenCost",
                    "cache_creation_input_token_cost_above_1hr": "cacheCreationInputTokenCostAbove1hr",
                    "cache_read_input_token_cost": "cacheReadInputTokenCost"]
        var result: [String: Override] = [:]
        for name in Set(models.map(bareName)) {
            guard let entry = table[name] as? [String: Any], entry["input_cost_per_token"] is NSNumber else { continue }
            result[name] = keys.reduce(into: [:]) { out, key in
                if let value = entry[key.key] as? NSNumber { out[key.value] = value.doubleValue }
            }
        }
        return result
    }

    func savedOverrides() -> [String: Override] {
        guard let data = try? Data(contentsOf: configURL),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let defaults = json["defaults"] as? [String: Any] else { return [:] }
        return defaults["pricingOverrides"] as? [String: Override] ?? [:]
    }

    func writeConfig(_ overrides: [String: Override]) throws {
        let config: [String: Any] = [
            "defaults": ["pricingOverrides": overrides],
            "pi": ["stores": [["name": "omp", "path": NSHomeDirectory() + "/.omp/agent/sessions"]]],
        ]
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try JSONSerialization.data(withJSONObject: config, options: [.prettyPrinted, .sortedKeys]).write(to: configURL, options: .atomic)
    }

    /// 回傳這次新增或變動了價格的模型。
    func update(missing: Set<String>) async -> Set<String> {
        guard !missing.isEmpty, let table = await table() else { return [] }
        let old = savedOverrides()
        let found = Self.overrides(for: missing, table: table)
        let changed = Set(found.filter { old[$0.key] != $0.value }.keys)
        if !changed.isEmpty { try? writeConfig(old.merging(found) { $1 }) }
        return changed
    }

    private func table() async -> [String: Any]? {
        let modified = (try? FileManager.default.attributesOfItem(atPath: tableURL.path))?[.modificationDate] as? Date
        if modified.map({ Date().timeIntervalSince($0) > 86_400 }) ?? true {
            if let (data, response) = try? await URLSession(configuration: .ephemeral).data(from: Self.source),
               (response as? HTTPURLResponse)?.statusCode == 200 {
                try? data.write(to: tableURL, options: .atomic)
            } else if modified != nil {
                // 離線時沿用舊表，隔天再試。
                try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: tableURL.path)
            }
        }
        guard let data = try? Data(contentsOf: tableURL) else { return nil }
        return try? JSONSerialization.jsonObject(with: data) as? [String: Any]
    }
}
