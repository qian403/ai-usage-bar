import SwiftUI

struct EfficiencyPage: View {
    enum Topic: String, CaseIterable { case commits = "Commit", cache = "快取" }
    let from, through: String
    let tool: String?
    @State private var topic: Topic = .commits

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Picker("項目", selection: $topic) { ForEach(Topic.allCases, id: \.self) { Text($0.rawValue) } }
                .pickerStyle(.segmented).labelsHidden().fixedSize()
            switch topic {
            case .commits: CommitCostView(from: from, through: through, tool: tool)
            case .cache: CacheRateView(from: from, through: through, tool: tool)
            }
        }
        .padding([.horizontal, .top], 20)
    }
}
