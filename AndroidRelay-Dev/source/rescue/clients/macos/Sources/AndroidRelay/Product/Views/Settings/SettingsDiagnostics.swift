import AndroidRelayCore
import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct DiagnosticsSummary: Equatable {
  struct Row: Equatable, Identifiable {
    let category: V2DiagnosticCategory
    let failures: Int64
    let lastFailureAgeSeconds: Int64
    let codes: [Int64]
    var id: String { category.rawValue }
  }
  let rows: [Row]
  let dropped: Int64

  init(export: V2DiagnosticExport) {
    var failures: [V2DiagnosticCategory: Int64] = [:]
    var ages: [V2DiagnosticCategory: Int64] = [:]
    var codes: [V2DiagnosticCategory: [Int64]] = [:]
    var dropped: Int64 = 0
    for event in export.events {
      switch event.event {
      case .failure:
        failures[event.category, default: 0] = Self.add(failures[event.category] ?? 0, event.count)
        ages[event.category] = min(ages[event.category] ?? .max, event.lastFailureAgeSeconds)
        if event.code != 0, !(codes[event.category] ?? []).contains(event.code), (codes[event.category] ?? []).count < 3 {
          codes[event.category, default: []].append(event.code)
        }
      case .dropped: dropped = Self.add(dropped, event.count)
      case .recovered, .retry, .closed, .counter: break
      }
    }
    rows = failures.filter { $0.value > 0 }.map { category, count in
      Row(category: category, failures: count, lastFailureAgeSeconds: ages[category] ?? 0, codes: codes[category] ?? [])
    }.sorted { $0.failures == $1.failures ? $0.category.rawValue < $1.category.rawValue : $0.failures > $1.failures }
    self.dropped = dropped
  }

  static func decode(_ data: Data) throws -> Self { Self(export: try V2JSON.decode(V2DiagnosticExport.self, from: data)) }

  private static func add(_ lhs: Int64, _ rhs: Int64) -> Int64 {
    let (value, overflow) = lhs.addingReportingOverflow(rhs)
    return overflow ? .max : value
  }

  static func title(_ category: V2DiagnosticCategory) -> String {
    switch category {
    case .authentication: L10n.render("인증 오류")
    case .replay: L10n.render("재전송 차단")
    case .format: L10n.render("형식 오류")
    case .clock: L10n.render("시각 불일치")
    case .transport: L10n.render("연결 오류")
    case .bridge: L10n.render("폰 앱 응답 오류")
    case .bluetooth: L10n.render("블루투스 오류")
    case .storage: L10n.render("저장 오류")
    case .permission: L10n.render("권한 오류")
    case .timeout: L10n.render("시간 초과")
    case .lifecycle: L10n.render("앱 실행 오류")
    }
  }
}

enum DiagnosticsExportState: Equatable {
  case idle, saving, saved, failed
  var message: String? {
    switch self {
    case .idle: nil
    case .saving: L10n.render("진단을 저장하는 중이에요.")
    case .saved: L10n.render("진단을 저장했어요.")
    case .failed: L10n.render("진단을 저장하지 못했어요.")
    }
  }
}

struct SettingsDiagnosticsSection: View {
  let isVisible: Bool
  @State private var summary: DiagnosticsSummary?
  @State private var loadFailed = false
  @State private var storageFailed = false
  @State private var exportState = DiagnosticsExportState.idle

  var body: some View {
    Section(L10n.render("진단")) {
      if let summary {
        if summary.rows.isEmpty {
          Text(L10n.render("최근 7일 동안 기록된 오류가 없어요.")).foregroundStyle(.secondary)
        }
        ForEach(summary.rows) { row in
          LabeledContent(DiagnosticsSummary.title(row.category)) {
            VStack(alignment: .trailing, spacing: RelayMetrics.Spacing.xxs) {
              Text(L10n.render("\(row.failures)회, 마지막 \(age(row.lastFailureAgeSeconds))")).monospacedDigit()
              if !row.codes.isEmpty {
                Text(L10n.render("코드 \(codeList(row))"))
                  .font(.caption.monospaced()).foregroundStyle(.secondary)
              }
            }
          }
        }
        if summary.dropped > 0 {
          Text(L10n.render("기록하지 못한 진단 \(summary.dropped)건")).font(.caption).foregroundStyle(.secondary)
        }
      } else if loadFailed {
        Text(L10n.render("진단을 불러오지 못했어요.")).foregroundStyle(.secondary)
      }
      if storageFailed {
        Label(L10n.render("진단 기록을 이 Mac에 저장하지 못하고 있어요."), systemImage: "exclamationmark.triangle")
          .font(.caption).foregroundStyle(RelayStatusColor.warning)
      }
      SettingsAdaptiveRow {
        SettingsExplanation(title: L10n.render("진단 내보내기"),
          detail: L10n.render("오류 종류와 횟수만 파일로 저장해요. 전화번호, 문자 내용, 키는 넣지 않아요."))
      } trailing: {
        Button(L10n.render("내보내기"), action: export).disabled(exportState == .saving)
      }
      .settingsSearchTarget("diagnostics")
      if let message = exportState.message {
        Text(message).font(.caption).foregroundStyle(exportState == .failed ? RelayStatusColor.danger : Color.secondary)
      }
    }
    .task(id: isVisible) {
      guard isVisible else { return }
      await reload()
    }
  }

  private func codeList(_ row: DiagnosticsSummary.Row) -> String {
    row.codes.map(String.init).joined(separator: ", ")
  }

  private func age(_ seconds: Int64) -> String {
    RelayFormat.relative(Date().addingTimeInterval(-TimeInterval(seconds)))
  }

  private func reload() async {
    do {
      summary = try DiagnosticsSummary.decode(await ProductDiagnostics.shared.exportBluetoothDiagnostics())
      loadFailed = false
    } catch {
      summary = nil; loadFailed = true
    }
    storageFailed = await ProductDiagnostics.shared.storageFailed
  }

  private func export() {
    let panel = NSSavePanel()
    panel.nameFieldStringValue = ProductName.app + " Diagnostics.json"
    panel.allowedContentTypes = [.json]
    panel.canCreateDirectories = true
    guard panel.runModal() == .OK, let url = panel.url else { return }
    exportState = .saving
    Task {
      do {
        try await ProductDiagnostics.shared.writeExport(to: url)
        exportState = .saved
      } catch { exportState = .failed }
      await reload()
    }
  }
}
