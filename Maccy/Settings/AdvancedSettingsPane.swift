import SwiftUI
import Defaults

struct AdvancedSettingsPane: View {
  @State private var confirmAnalyticsReset = false
  @State private var semanticIndex = SemanticIndex.shared

  var body: some View {
    VStack(alignment: .leading) {
      Defaults.Toggle(key: .ignoreEvents) {
        Text("TurnOff", tableName: "AdvancedSettings")
      }
      Text("TurnOffDescription", tableName: "AdvancedSettings")
        .fixedSize(horizontal: false, vertical: true)
        .foregroundStyle(.gray)
        .controlSize(.small)
      Text("TurnOffShellScript", tableName: "AdvancedSettings")
        .fixedSize(horizontal: false, vertical: true)
        .foregroundStyle(.gray)
        .font(.system(size: 11, design: .monospaced))
        .controlSize(.small)
        .padding(.vertical, 2)
      Text("TurnOffViaMenuIconDescription", tableName: "AdvancedSettings")
        .fixedSize(horizontal: false, vertical: true)
        .foregroundStyle(.gray)
        .controlSize(.small)
      Text("TurnOffNextShellScript", tableName: "AdvancedSettings")
        .fixedSize(horizontal: false, vertical: true)
        .foregroundStyle(.gray)
        .font(.system(size: 11, design: .monospaced))
        .controlSize(.small)
        .padding(.vertical, 2)

      Divider()

      Defaults.Toggle(key: .clearOnQuit) {
        Text("ClearHistoryOnQuit", tableName: "AdvancedSettings")
      }.help(Text("ClearHistoryOnQuitTooltip", tableName: "AdvancedSettings"))

      Defaults.Toggle(key: .clearSystemClipboard) {
        Text("ClearSystemClipboard", tableName: "AdvancedSettings")
      }.help(Text("ClearSystemClipboardTooltip", tableName: "AdvancedSettings"))

      Divider()

      Defaults.Toggle(key: .analyticsEnabled) {
        Text("Keep local clipboard insights")
      }
      Text("Stores content-free counts and application metadata in a separate local database.")
        .fixedSize(horizontal: false, vertical: true)
        .foregroundStyle(.gray)
        .controlSize(.small)

      Defaults.Toggle(key: .semanticSearchEnabled) {
        Text("Experimental semantic search")
      }
      Text("Uses Apple's on-device language embeddings. Clipboard text is never sent off this Mac.")
        .fixedSize(horizontal: false, vertical: true)
        .foregroundStyle(.gray)
        .controlSize(.small)

      if let error = semanticIndex.lastError {
        Label(error.localizedDescription, systemImage: "exclamationmark.triangle")
          .font(.caption)
          .foregroundStyle(.secondary)
          .fixedSize(horizontal: false, vertical: true)
      }

      HStack {
        Button("Rebuild Semantic Index") {
          Task { @MainActor in
            await SemanticIndex.shared.reset()
            SemanticIndex.shared.backfillHistory()
          }
        }
        Button("Reset Analytics…", role: .destructive) {
          confirmAnalyticsReset = true
        }
      }
    }
    .frame(minWidth: 350, maxWidth: 450)
    .padding()
    .alert("Reset all analytics?", isPresented: $confirmAnalyticsReset) {
      Button("Cancel", role: .cancel) {}
      Button("Reset", role: .destructive) {
        Task { @MainActor in
          await Analytics.shared.resetAll()
        }
      }
    } message: {
      Text("This permanently removes lifetime aggregates. Clearing clipboard history does not.")
    }
  }
}

#Preview {
  AdvancedSettingsPane()
    .environment(\.locale, .init(identifier: "en"))
}
