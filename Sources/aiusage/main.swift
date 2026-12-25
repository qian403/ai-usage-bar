import Foundation
import UsageCore

// 終端機狀態列用：印出一行額度。沒有可用的資料時什麼都不印。
let line = Status.read()?.line(all: CommandLine.arguments.contains("--all"), at: Date()) ?? ""
if !line.isEmpty { print(line) }
