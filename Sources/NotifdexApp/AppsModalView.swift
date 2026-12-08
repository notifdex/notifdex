#if os(macOS)
import NotifdexCore
import SwiftUI

@MainActor
struct AppsModalView: View {
    @ObservedObject var model: AppModel

    var body: some View {
        let configuredApps = model.state.settings?.apps ?? []
        return VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(configuredApps.enumerated()), id: \.element.id) { index, app in
                    if index > 0 {
                        Rectangle()
                            .fill(Color.primary.opacity(0.08))
                            .frame(height: 0.5)
                    }
                    HStack(spacing: 12) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(app.name)
                                .font(.system(size: 13.5, weight: .medium))
                            let summaries = model.state.summaries.filter { app.labels.contains($0.appLabel) }
                            let count = summaries.reduce(0) { $0 + $1.count }
                            HStack(spacing: 6) {
                                Text(count == 0 ? "Awaiting first alert" : "\(count) saved")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                if let last = summaries.map(\.lastCapturedAt).max() {
                                    Text("·")
                                        .font(.caption)
                                        .foregroundStyle(.tertiary)
                                    Text(Date(timeIntervalSince1970: last), style: .relative)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                        Spacer(minLength: 12)
                        Toggle(app.name, isOn: Binding(
                            get: { app.enabled },
                            set: { enabled in
                                model.change { settings in
                                    if let idx = settings.apps.firstIndex(where: { $0.id == app.id }) {
                                        settings.apps[idx].enabled = enabled
                                    }
                                }
                            }
                        ))
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .disabled(!model.state.ready || model.saving)
                    }
                    .padding(.vertical, 9)
                }
            }

            Rectangle()
                .fill(Color.primary.opacity(0.09))
                .frame(height: 0.5)

            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 12) {
                    TextField("Custom app notification label", text: $model.customLabel)
                        .textFieldStyle(.plain)
                        .font(.callout)
                        .padding(.vertical, 6)
                        .overlay(alignment: .bottom) {
                            Rectangle()
                                .fill(Color.primary.opacity(0.14))
                                .frame(height: 0.5)
                        }

                    Button("Add app") {
                        let label = model.customLabel
                        model.change({ try $0.addCustomApp(label: label) }) {
                            model.customLabel = ""
                        }
                    }
                    .buttonStyle(NotifdexGlassButtonStyle(emphasis: .prominent))
                    .disabled(model.customLabel.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !model.state.ready || model.saving)
                }
                Text("App labels must match notifications as shown by macOS. Enable each app you want to collect.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}
#endif
