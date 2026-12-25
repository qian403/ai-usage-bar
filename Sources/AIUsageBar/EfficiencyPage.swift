import SwiftUI
import UsageCore

struct EfficiencyPage: View {
    enum Topic: String, CaseIterable { case commits, cache; var label: String { self == .commits ? "Commit" : loc("Cache") } }
    let from, through: String
    let tool: String?
    @State private var topic: Topic = .commits

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Picker(loc("Topic"), selection: $topic) { ForEach(Topic.allCases, id: \.self) { Text($0.label) } }
                .pickerStyle(.segmented).labelsHidden().fixedSize()
            switch topic {
            case .commits: CommitCostView(from: from, through: through, tool: tool)
            case .cache: CacheRateView(from: from, through: through, tool: tool)
            }
        }
        .padding([.horizontal, .top], 20)
    }
}
