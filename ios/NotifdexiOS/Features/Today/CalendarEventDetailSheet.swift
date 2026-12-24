import NotifdexCore
import SwiftUI
import UIKit

struct CalendarEventDetailSheet: View {
    let event: CalendarEventRecord
    let linkedAlerts: [InboxEntry]
    let onOpenAlert: (InboxEntry) -> Void
    let onUnlinkAlert: (Int64) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(event.displayTitle).font(.headline)
                        Text("\(event.calendarTitle) · \(event.sourceTitle)")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                        if event.isAllDay {
                            Label("All day", systemImage: "clock").font(.subheadline)
                        } else {
                            Label(
                                "\(event.startDate, style: .date) · \(event.startDate, style: .time) – \(event.endDate, style: .time)",
                                systemImage: "clock"
                            )
                            .font(.subheadline)
                        }
                        if let location = event.location {
                            Label(location, systemImage: "mappin.and.ellipse")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                    }
                    if let meetingURL = event.meetingURL {
                        Button {
                            UIApplication.shared.open(meetingURL)
                        } label: {
                            Label("Join Meeting", systemImage: "video.fill")
                        }
                    }
                }

                if !linkedAlerts.isEmpty {
                    Section("Linked Alerts & Follow-ups") {
                        ForEach(linkedAlerts) { alert in
                            HStack {
                                Button {
                                    onOpenAlert(alert)
                                } label: {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(alert.title.isEmpty ? alert.body : alert.title)
                                            .font(.subheadline.weight(.medium))
                                            .foregroundStyle(.primary)
                                        Text(alert.app)
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                }
                                Spacer()
                                Button(role: .destructive) {
                                    onUnlinkAlert(alert.id)
                                } label: {
                                    Image(systemName: "xmark.circle")
                                }
                                .buttonStyle(.borderless)
                            }
                        }
                    }
                }

                if let notes = event.notes {
                    Section("Notes") {
                        Text(notes).font(.subheadline)
                    }
                }
            }
            .navigationTitle("Event Details")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }
}
