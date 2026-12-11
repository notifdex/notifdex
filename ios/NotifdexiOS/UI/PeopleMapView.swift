import NotifdexCore
import SwiftUI
import UIKit

struct PeopleMapView: View {
    @ObservedObject var viewModel: AppViewModel
    let onOpenProfile: (String) -> Void

    @Environment(\.colorScheme) private var colorScheme
    @State private var inspectedNode: RelationshipNode?
    @State private var zoom: CGFloat = 1.0
    @State private var offset: CGSize = .zero
    @GestureState private var gestureMagnification: CGFloat = 1.0
    @GestureState private var gestureDragOffset: CGSize = .zero

    static let minZoom: CGFloat = 0.6
    static let maxZoom: CGFloat = 3.5

    static func clampedZoom(_ value: CGFloat) -> CGFloat {
        min(maxZoom, max(minZoom, value))
    }

    private var effectiveZoom: CGFloat {
        Self.clampedZoom(zoom * gestureMagnification)
    }

    private var effectiveOffset: CGSize {
        CGSize(
            width: offset.width + gestureDragOffset.width,
            height: offset.height + gestureDragOffset.height
        )
    }

    static let workspacePalette: [Color] = [
        NotifdexTheme.prussian,
        NotifdexTheme.vermilion,
        NotifdexTheme.celadon,
        NotifdexTheme.sienna,
        Color(red: 0.56, green: 0.42, blue: 0.74),
        Color(red: 0.24, green: 0.60, blue: 0.66),
    ]

    private var workspaceColorMap: [String: Color] {
        var map: [String: Color] = [:]
        for (index, workspace) in viewModel.workspaces.enumerated() {
            map[workspace.id] = Self.workspacePalette[index % Self.workspacePalette.count]
        }
        return map
    }

    var body: some View {
        let nodes = viewModel.filteredMapNodes
        let layout = RelationshipMapLayout.compute(
            nodes: nodes,
            maxVisibleNodes: 48,
            workspaceOrder: viewModel.workspaces.map(\.id)
        )
        let colorMap = workspaceColorMap
        let categories = viewModel.relationshipSnapshot?.categories ?? []

        VStack(spacing: 0) {
            mapControlsBar(
                categories: categories,
                visibleCount: layout.positionedNodes.count,
                overflowCount: layout.overflowCount
            )
            Divider()

            if layout.positionedNodes.isEmpty {
                emptyMapState
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                GeometryReader { proxy in
                    let size = proxy.size
                    let baseDiameter = max(210, min(size.width, size.height) - 48)
                    let currentZoom = effectiveZoom
                    let currentOffset = effectiveOffset
                    let radiusScale = (baseDiameter / 2.0) * currentZoom
                    let center = CGPoint(
                        x: size.width / 2.0 + currentOffset.width,
                        y: size.height / 2.0 + currentOffset.height
                    )

                    ZStack {
                        Color(.systemGroupedBackground)
                            .ignoresSafeArea()
                            .contentShape(Rectangle())
                            .onTapGesture(count: 2) {
                                resetCamera()
                            }

                        Canvas { context, _ in
                            for ring in RelationshipRing.allCases {
                                let r = CGFloat(ring.normalizedRadius) * radiusScale
                                let rect = CGRect(x: center.x - r, y: center.y - r, width: r * 2, height: r * 2)
                                let path = Path(ellipseIn: rect)
                                let strokeColor = ring == .quiet
                                    ? Color.secondary.opacity(colorScheme == .dark ? 0.25 : 0.22)
                                    : Color.secondary.opacity(colorScheme == .dark ? 0.35 : 0.28)
                                let style = ring == .quiet
                                    ? StrokeStyle(lineWidth: 1, dash: [4, 4])
                                    : StrokeStyle(lineWidth: 1)
                                context.stroke(path, with: .color(strokeColor), style: style)
                            }
                        }
                        .allowsHitTesting(false)

                        ForEach(RelationshipRing.allCases) { ring in
                            let r = CGFloat(ring.normalizedRadius) * radiusScale
                            Text(ring.shortLabel)
                                .font(.system(size: 9.5, weight: .medium))
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 1.5)
                                .background(
                                    Capsule()
                                        .fill(colorScheme == .dark ? Color(.secondarySystemBackground).opacity(0.85) : Color.white.opacity(0.85))
                                )
                                .position(x: center.x, y: center.y - r)
                                .allowsHitTesting(false)
                        }

                        // Center "You" marker
                        Circle()
                            .fill(NotifdexTheme.prussian)
                            .frame(width: 34, height: 34)
                            .overlay(
                                Text("You")
                                    .font(.caption2.weight(.bold))
                                    .foregroundStyle(.white)
                            )
                            .shadow(color: NotifdexTheme.prussian.opacity(0.28), radius: 5, y: 2)
                            .position(center)
                            .allowsHitTesting(false)

                        ForEach(layout.positionedNodes) { positioned in
                            let node = positioned.node
                            let x = center.x + CGFloat(positioned.normalizedX) * radiusScale
                            let y = center.y + CGFloat(positioned.normalizedY) * radiusScale
                            let tint = nodeColor(for: node, colorMap: colorMap)
                            let diameter = CGFloat(30.0 * positioned.nodeScale)

                            Button {
                                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                                inspectedNode = node
                            } label: {
                                VStack(spacing: 2) {
                                    ZStack(alignment: .topTrailing) {
                                        Circle()
                                            .fill(tint.opacity(colorScheme == .dark ? 0.30 : 0.18))
                                            .frame(width: diameter, height: diameter)
                                            .overlay(
                                                Circle()
                                                    .strokeBorder(tint, lineWidth: node.pinned ? 2.2 : 1.3)
                                            )
                                            .overlay(
                                                Text(ContactSuggestions.initials(for: node.displayName))
                                                    .font(.system(size: max(10, diameter * 0.34), weight: .semibold))
                                                    .foregroundStyle(tint)
                                            )

                                        if node.pinned {
                                            Image(systemName: "pin.fill")
                                                .font(.system(size: 8.5, weight: .bold))
                                                .foregroundStyle(.white)
                                                .padding(3)
                                                .background(Circle().fill(NotifdexTheme.sienna))
                                                .offset(x: 4, y: -4)
                                        } else if node.openFollowUpCount > 0 {
                                            Circle()
                                                .fill(NotifdexTheme.vermilion)
                                                .frame(width: 8, height: 8)
                                                .offset(x: 2, y: -2)
                                        }
                                    }

                                    Text(shortLabel(for: node.displayName))
                                        .font(.system(size: 10.5, weight: .medium))
                                        .foregroundStyle(.primary)
                                        .lineLimit(1)
                                        .padding(.horizontal, 5)
                                        .padding(.vertical, 1)
                                        .background(
                                            Capsule()
                                                .fill(colorScheme == .dark ? Color(.secondarySystemBackground).opacity(0.88) : Color.white.opacity(0.86))
                                        )
                                }
                            }
                            .buttonStyle(.plain)
                            .position(x: x, y: y)
                            .accessibilityLabel("\(node.displayName), \(node.effectiveRing.displayName), \(node.interactionCount) interactions")
                        }
                    }
                    .contentShape(Rectangle())
                    .gesture(
                        DragGesture(minimumDistance: 8)
                            .updating($gestureDragOffset) { value, state, _ in
                                state = value.translation
                            }
                            .onEnded { value in
                                offset = CGSize(
                                    width: offset.width + value.translation.width,
                                    height: offset.height + value.translation.height
                                )
                            }
                    )
                    .simultaneousGesture(
                        MagnifyGesture()
                            .updating($gestureMagnification) { value, state, _ in
                                state = value.magnification
                            }
                            .onEnded { value in
                                zoom = Self.clampedZoom(zoom * value.magnification)
                            }
                    )
                    .clipped()
                    .overlay(alignment: .bottomTrailing) {
                        HStack(spacing: 6) {
                            if zoom != 1.0 || offset != .zero {
                                Button {
                                    resetCamera()
                                } label: {
                                    Image(systemName: "arrow.counterclockwise")
                                        .font(.caption.weight(.semibold))
                                        .frame(width: 32, height: 32)
                                        .background(.ultraThinMaterial, in: Circle())
                                }
                                .accessibilityLabel("Reset Map Zoom")
                            }

                            HStack(spacing: 0) {
                                Button {
                                    stepZoom(by: 0.78)
                                } label: {
                                    Image(systemName: "minus")
                                        .font(.caption.weight(.semibold))
                                        .frame(width: 34, height: 32)
                                }
                                .disabled(zoom <= Self.minZoom + 0.01)
                                .accessibilityLabel("Zoom Out")

                                Divider()
                                    .frame(height: 16)

                                Button {
                                    stepZoom(by: 1.28)
                                } label: {
                                    Image(systemName: "plus")
                                        .font(.caption.weight(.semibold))
                                        .frame(width: 34, height: 32)
                                }
                                .disabled(zoom >= Self.maxZoom - 0.01)
                                .accessibilityLabel("Zoom In")
                            }
                            .background(.ultraThinMaterial, in: Capsule())
                        }
                        .padding(12)
                    }
                    .overlay(alignment: .bottomLeading) {
                        if layout.overflowCount > 0 {
                            Text("+\(layout.overflowCount) more in List")
                                .font(.caption2.weight(.medium))
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 5)
                                .background(.ultraThinMaterial, in: Capsule())
                                .padding(12)
                        }
                    }
                }
            }
        }
        .sheet(item: $inspectedNode) { node in
            let latest = viewModel.relationshipNode(for: node.personID) ?? node
            PeopleMapNodeInspectorSheet(
                node: latest,
                viewModel: viewModel,
                onOpenProfile: {
                    inspectedNode = nil
                    onOpenProfile(node.personID)
                }
            )
            .presentationDetents([.medium, .large])
        }
    }

    private func mapControlsBar(categories: [String], visibleCount: Int, overflowCount: Int) -> some View {
        VStack(spacing: 8) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(IOSPeopleMapActivityFilter.allCases) { filter in
                        FilterChip(
                            title: filter.rawValue,
                            count: nil,
                            color: activityChipColor(filter),
                            isSelected: viewModel.mapActivityFilter == filter
                        ) {
                            viewModel.mapActivityFilter = filter
                        }
                    }
                }
                .padding(.horizontal, 16)
            }

            HStack(spacing: 8) {
                Menu {
                    ForEach(RelationshipActivityWindow.allCases) { window in
                        Button {
                            viewModel.mapActivityWindow = window
                        } label: {
                            if viewModel.mapActivityWindow == window {
                                Label(window.displayName, systemImage: "checkmark")
                            } else {
                                Text(window.displayName)
                            }
                        }
                    }
                } label: {
                    Label(viewModel.mapActivityWindow.shortLabel, systemImage: "calendar")
                        .font(.caption.weight(.semibold))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(Capsule().fill(Color(.secondarySystemBackground)))
                        .foregroundStyle(.primary)
                }

                if !categories.isEmpty {
                    Menu {
                        Button {
                            viewModel.mapCategoryFilter = nil
                        } label: {
                            if viewModel.mapCategoryFilter == nil {
                                Label("All Categories", systemImage: "checkmark")
                            } else {
                                Text("All Categories")
                            }
                        }
                        Divider()
                        ForEach(categories, id: \.self) { category in
                            Button {
                                viewModel.mapCategoryFilter = category
                            } label: {
                                if viewModel.mapCategoryFilter == category {
                                    Label(category, systemImage: "checkmark")
                                } else {
                                    Text(category)
                                }
                            }
                        }
                    } label: {
                        Label(viewModel.mapCategoryFilter ?? "Category", systemImage: "tag")
                            .font(.caption.weight(.semibold))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(
                                Capsule().fill(
                                    viewModel.mapCategoryFilter != nil
                                        ? NotifdexTheme.prussian
                                        : Color(.secondarySystemBackground)
                                )
                            )
                            .foregroundStyle(viewModel.mapCategoryFilter != nil ? .white : .primary)
                    }
                }

                Spacer()

                Text("\(visibleCount) shown")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 16)
        }
        .padding(.vertical, 8)
    }

    private var emptyMapState: some View {
        ContentUnavailableView {
            Label("No People on Map", systemImage: "circle.hexagongrid")
        } description: {
            Text("Adjust the activity filter, workspace, or time window to see people here.")
        } actions: {
            if viewModel.mapActivityFilter != .all
                || viewModel.mapCategoryFilter != nil
                || viewModel.selectedWorkspaceID != nil
                || !viewModel.peopleSearchText.isEmpty {
                Button("Reset Filters") {
                    viewModel.mapActivityFilter = .all
                    viewModel.mapCategoryFilter = nil
                    viewModel.selectedWorkspaceID = nil
                    viewModel.peopleSearchText = ""
                }
                .buttonStyle(.bordered)
            }
        }
    }

    private func stepZoom(by factor: CGFloat) {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        withAnimation(.snappy(duration: 0.2)) {
            zoom = Self.clampedZoom(zoom * factor)
        }
    }

    private func resetCamera() {
        withAnimation(.snappy(duration: 0.25)) {
            zoom = 1.0
            offset = .zero
        }
    }

    private func nodeColor(for node: RelationshipNode, colorMap: [String: Color]) -> Color {
        if let firstWorkspaceID = node.workspaceIDs.first, let color = colorMap[firstWorkspaceID] {
            return color
        }
        return NotifdexTheme.prussian
    }

    private func activityChipColor(_ filter: IOSPeopleMapActivityFilter) -> Color {
        switch filter {
        case .all: NotifdexTheme.prussian
        case .active: NotifdexTheme.celadon
        case .goneQuiet: .secondary
        case .pinned: NotifdexTheme.sienna
        case .needsFollowUp: NotifdexTheme.vermilion
        }
    }

    private func shortLabel(for name: String) -> String {
        let parts = name.split(separator: " ")
        guard let first = parts.first else { return name }
        if parts.count > 1, let lastInitial = parts.last?.first {
            return "\(first) \(lastInitial)."
        }
        return String(first)
    }
}

private struct PeopleMapNodeInspectorSheet: View {
    let node: RelationshipNode
    @ObservedObject var viewModel: AppViewModel
    let onOpenProfile: () -> Void
    @Environment(\.dismiss) private var dismiss

    private var personWorkspaces: [WorkspaceRecord] {
        let idSet = Set(node.workspaceIDs)
        return viewModel.workspaces.filter { idSet.contains($0.id) }
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    HStack(spacing: 12) {
                        Circle()
                            .fill(NotifdexTheme.prussian.opacity(0.16))
                            .frame(width: 44, height: 44)
                            .overlay(
                                Text(ContactSuggestions.initials(for: node.displayName))
                                    .font(.headline)
                                    .foregroundStyle(NotifdexTheme.prussian)
                            )
                        VStack(alignment: .leading, spacing: 3) {
                            HStack(spacing: 6) {
                                Text(node.displayName)
                                    .font(.headline)
                                if node.pinned {
                                    Image(systemName: "pin.fill")
                                        .font(.caption)
                                        .foregroundStyle(NotifdexTheme.sienna)
                                }
                            }
                            HStack(spacing: 6) {
                                Text(node.effectiveRing.displayName)
                                    .font(.caption.weight(.medium))
                                    .foregroundStyle(.secondary)
                                if !node.category.isEmpty {
                                    Text("· \(node.category)")
                                        .font(.caption)
                                        .foregroundStyle(NotifdexTheme.prussian)
                                }
                            }
                        }
                    }
                    .padding(.vertical, 2)

                    Button {
                        onOpenProfile()
                    } label: {
                        Label("Open Full Profile", systemImage: "person.text.rectangle")
                            .font(.body.weight(.semibold))
                    }
                }

                Section("Activity (\(viewModel.mapActivityWindow.displayName))") {
                    LabeledContent("Interactions") {
                        HStack(spacing: 6) {
                            Text("\(node.interactionCount)")
                                .font(.body.monospacedDigit().weight(.semibold))
                            Label(node.trend.displayName, systemImage: node.trend.symbol)
                                .font(.caption.weight(.medium))
                                .foregroundStyle(.secondary)
                        }
                    }
                    if let lastAt = node.lastInteractionAt {
                        LabeledContent("Last Seen") {
                            CalmRelativeTimeText(timestamp: lastAt)
                                .foregroundStyle(.secondary)
                        }
                    }
                    if node.openFollowUpCount > 0 {
                        LabeledContent("Open Follow-ups", value: "\(node.openFollowUpCount)")
                    }
                    if !node.topApps.isEmpty {
                        LabeledContent("Top Apps") {
                            Text(node.topApps.prefix(3).map { "\($0.app) (\($0.count))" }.joined(separator: ", "))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    if !personWorkspaces.isEmpty {
                        LabeledContent("Workspaces") {
                            Text(personWorkspaces.map(\.name).joined(separator: ", "))
                                .font(.caption)
                                .foregroundStyle(NotifdexTheme.prussian)
                        }
                    }
                }

                Section("Quick Map Controls") {
                    Toggle("Pin on Map", isOn: Binding(
                        get: { node.pinned },
                        set: { newValue in
                            viewModel.setRelationshipProfile(
                                for: node.personID,
                                pinned: newValue,
                                manualRing: node.manualRing,
                                category: node.category,
                                excludedFromNetwork: node.excludedFromNetwork
                            )
                        }
                    ))

                    Picker("Ring Placement", selection: Binding<RelationshipRing?>(
                        get: { node.manualRing },
                        set: { newRing in
                            viewModel.setRelationshipProfile(
                                for: node.personID,
                                pinned: node.pinned,
                                manualRing: newRing,
                                category: node.category,
                                excludedFromNetwork: node.excludedFromNetwork
                            )
                        }
                    )) {
                        Text("Automatic (\(node.computedRing.shortLabel))").tag(Optional<RelationshipRing>.none)
                        ForEach(RelationshipRing.allCases) { ring in
                            Text(ring.displayName).tag(Optional(ring))
                        }
                    }
                }
            }
            .navigationTitle("Relationship")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }
}
