import NotifdexCore
import SwiftUI
import UIKit

struct PeopleMapScreen: View {
    @Bindable var store: PeopleStore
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
        for (index, workspace) in store.workspaces.enumerated() {
            map[workspace.id] = Self.workspacePalette[index % Self.workspacePalette.count]
        }
        return map
    }

    var body: some View {
        let nodes = store.filteredMapNodes
        let layout = RelationshipMapLayout.compute(
            nodes: nodes,
            maxVisibleNodes: 48,
            workspaceOrder: store.workspaces.map(\.id)
        )
        let colorMap = workspaceColorMap
        let categories = store.relationshipSnapshot?.categories ?? []

        VStack(spacing: 0) {
            PeopleMapControlsBar(
                store: store,
                categories: categories,
                visibleCount: layout.positionedNodes.count
            )
            Divider()

            if store.relationshipSnapshot == nil && store.isLoadingRelationshipSnapshot {
                VStack(spacing: 12) {
                    ProgressView()
                    Text("Building People Map…")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if layout.positionedNodes.isEmpty {
                emptyMapState
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                mapCanvas(layout: layout, colorMap: colorMap)
            }
        }
        .task(id: store.mapActivityWindow) {
            await store.loadRelationshipSnapshotIfNeeded()
        }
        .sheet(item: $inspectedNode) { node in
            let latest = store.relationshipNode(for: node.personID) ?? node
            PeopleMapInspectorSheet(
                node: latest,
                store: store,
                onOpenProfile: {
                    inspectedNode = nil
                    onOpenProfile(node.personID)
                }
            )
            .presentationDetents([.medium, .large])
        }
    }

    private func mapCanvas(
        layout: RelationshipMapLayout,
        colorMap: [String: Color]
    ) -> some View {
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
                    mapNodeButton(
                        positioned: positioned,
                        center: center,
                        radiusScale: radiusScale,
                        colorMap: colorMap
                    )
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
                zoomControlsOverlay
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

    private func mapNodeButton(
        positioned: PositionedRelationshipNode,
        center: CGPoint,
        radiusScale: CGFloat,
        colorMap: [String: Color]
    ) -> some View {
        let node = positioned.node
        let x = center.x + CGFloat(positioned.normalizedX) * radiusScale
        let y = center.y + CGFloat(positioned.normalizedY) * radiusScale
        let tint = nodeColor(for: node, colorMap: colorMap)
        let diameter = CGFloat(30.0 * positioned.nodeScale)

        return Button {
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

    private var zoomControlsOverlay: some View {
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

    private var emptyMapState: some View {
        ContentUnavailableView {
            Label("No People on Map", systemImage: "circle.hexagongrid")
        } description: {
            Text("Adjust the activity filter, workspace, or time window to see people here.")
        } actions: {
            if store.mapActivityFilter != .all
                || store.mapCategoryFilter != nil
                || store.selectedWorkspaceID != nil
                || !store.searchText.isEmpty {
                Button("Reset Filters") {
                    store.mapActivityFilter = .all
                    store.mapCategoryFilter = nil
                    store.selectedWorkspaceID = nil
                    store.searchText = ""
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

    private func shortLabel(for name: String) -> String {
        let parts = name.split(separator: " ")
        guard let first = parts.first else { return name }
        if parts.count > 1, let lastInitial = parts.last?.first {
            return "\(first) \(lastInitial)."
        }
        return String(first)
    }
}
