import Foundation
import UsageCore

// 終端機狀態列用：印出一行額度。沒有可用的資料時什麼都不印。
let arguments = CommandLine.arguments, status = Status.read(), now = Date()
Localization.use(status?.language)
let line = (arguments.contains("--others") ? status?.othersLine(environment: ProcessInfo.processInfo.environment, at: now)
                                           : status?.line(all: arguments.contains("--all"), at: now)) ?? ""
if !line.isEmpty { print(line) }
