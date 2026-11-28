#if os(macOS)
import SwiftUI
import NotifdexCore

enum PeopleDisplayMode: String, CaseIterable, Identifiable {
    case list = "List"
    case map = "Map"

    var id: Self { self }

    var symbol: String {
        switch self {
        case .list: "list.bullet"
        case .map: "circle.hexagongrid"
        }
    }
}

enum PeopleMapActivityFilter: String, CaseIterable, Identifiable {
    case all = "All"
    case active = "Active"
    case goneQuiet = "Gone quiet"
    case pinned = "Pinned"
    case needsFollowUp = "Follow-ups"

    var id: Self { self }
}

struct PeopleMapView: View {
    @ObservedObject var model: WorkflowModel
    let tokens: ThemeTokens
    let ready: Bool
    @Environment(\.colorScheme) private var colorScheme

    private static let workspacePalette: [Color] = [
        Color(red: 0.25, green: 0.52, blue: 0.78), // Prussian
        Color(red: 0.80, green: 0.36, blue: 0.28), // Vermilion
        Color(red: 0.28, green: 0.62, blue: 0.48), // Celadon
        Color(red: 0.76, green: 0.52, blue: 0.24), // Sienna
        Color(red: 0.56, green: 0.42, blue: 0.74), // Plum
        Color(red: 0.24, green: 0.60, blue: 0.66)  // Teal
    ]

    private var filteredNodes: [RelationshipNode] {
        guard let snapshot = model.relationshipSnapshot else { return [] }
        let search = model.search.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return snapshot.nodes.filter { node in
            if node.excludedFromNetwork { return false }
            if let ws = model.workspaceID, !node.workspaceIDs.contains(ws) { return false }
            if let cat = model.mapCategoryFilter, node.category.caseInsensitiveCompare(cat) != .orderedSame {
                return false
            }
            switch model.mapActivityFilter {
            case .all: break
            case .active:
                if node.interactionCount == 0 && !node.isManualPlacement { return false }
            case .goneQuiet:
                if !node.isGoneQuiet { return false }
            case .pinned:
                if !node.pinned { return false }
            case .needsFollowUp:
                if node.openFollowUpCount == 0 { return false }
            }
            if !search.isEmpty {
                let matchesName = node.displayName.lowercased().contains(search)
                let matchesCategory = node.category.lowercased().contains(search)
                let matchesApp = node.appCounts.keys.contains { $0.lowercased().contains(search) }
                if !matchesName && !matchesCategory && !matchesApp { return false }
            }
            return true
        }
    }

    private var workspaceColorMap: [String: Color] {
        var map: [String: Color] = [:]
        for (index, workspace) in model.workspaces.enumerated() {
            map[workspace.id] = Self.workspacePalette[index % Self.workspacePalette.count]
        }
        return map
    }

    var body: some View {
        let nodes = filteredNodes
        let layout = RelationshipMapLayout.compute(
            nodes: nodes,
            maxVisibleNodes: 48,
            workspaceOrder: model.workspaces.map(\.id)
        )
        let colorMap = workspaceColorMap
        let categories = model.relationshipSnapshot?.categories ?? []

        VStack(spacing: 0) {
            mapControlsBar(
                categories: categories,
                visibleCount: layout.positionedNodes.count,
                overflowCount: layout.overflowCount
            )

            GeometryReader { proxy in
                let size = proxy.size
                let baseDiameter = max(180, min(size.width, size.height) - 72)
                let radiusScale = (baseDiameter / 2.0) * model.mapZoom
                let center = CGPoint(
                    x: size.width / 2.0 + model.mapOffset.width,
                    y: size.height / 2.0 + model.mapOffset.height
                )

                ZStack {
                    // Background pan target
                    Color.clear
                        .contentShape(Rectangle())
                        .gesture(
                            DragGesture(minimumDistance: 3)
                                .onChanged { value in
                                    model.mapOffset = CGSize(
                                        width: model.mapDragStartOffset.width + value.translation.width,
                                        height: model.mapDragStartOffset.height + value.translation.height
                                    )
                                }
                                .onEnded { _ in
                                    model.mapDragStartOffset = model.mapOffset
                                }
                        )
                        .gesture(
                            MagnificationGesture()
                                .onChanged { scale in
                                    let clamped = min(2.2, max(0.65, scale))
                                    model.mapZoom = clamped
                                }
                        )

                    // Concentric frequency rings
                    Canvas { context, _ in
                        for ring in RelationshipRing.allCases {
                            let r = CGFloat(ring.normalizedRadius) * radiusScale
                            let rect = CGRect(x: center.x - r, y: center.y - r, width: r * 2, height: r * 2)
                            let path = Path(ellipseIn: rect)
                            let strokeColor = ring == .quiet
                                ? tokens.hairline.opacity(0.9)
                                : tokens.hairlineStrong.opacity(0.65)
                            let style = ring == .quiet
                                ? StrokeStyle(lineWidth: 1, dash: [4, 4])
                                : StrokeStyle(lineWidth: 1)
                            context.stroke(path, with: .color(strokeColor), style: style)
                        }
                    }
                    .allowsHitTesting(false)

                    // Ring labels along top vertical axis
                    ForEach(RelationshipRing.allCases) { ring in
                        let r = CGFloat(ring.normalizedRadius) * radiusScale
                        Text(ring.shortLabel)
                            .font(.system(size: 9.5, weight: .medium))
                            .foregroundStyle(.secondary.opacity(0.75))
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(
                                Capsule()
                                    .fill(colorScheme == .dark ? Color.black.opacity(0.35) : Color.white.opacity(0.7))
                            )
                            .position(x: center.x, y: center.y - r)
                            .allowsHitTesting(false)
                    }

                    // Center "You" hub
                    VStack(spacing: 3) {
                        ZStack {
                            Circle()
                                .fill(tokens.accent)
                                .frame(width: 34, height: 34)
                                .shadow(color: tokens.accent.opacity(0.28), radius: 8, y: 2)
                            Text("You")
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(tokens.accentText)
                        }
                    }
                    .position(center)
                    .allowsHitTesting(false)

                    // Person nodes
                    ForEach(layout.positionedNodes) { positioned in
                        let x = center.x + CGFloat(positioned.normalizedX) * radiusScale
                        let y = center.y + CGFloat(positioned.normalizedY) * radiusScale
                        let isSelected = model.person == positioned.node.personID
                        let isHovered = model.hoveredMapPersonID == positioned.node.personID
                        let accentColor = positioned.node.workspaceIDs.compactMap { colorMap[$0] }.first ?? tokens.accent

                        mapNodeButton(
                            positioned: positioned,
                            accentColor: accentColor,
                            isSelected: isSelected,
                            isHovered: isHovered
                        )
                        .position(x: x, y: y)
                        .zIndex(isSelected ? 4 : (isHovered ? 3 : 1))
                    }

                    // Empty overlay
                    if nodes.isEmpty {
                        emptyOverlay
                    }

                    // Floating hover HUD + legend
                    VStack {
                        Spacer()
                        HStack(alignment: .bottom, spacing: 12) {
                            if let hoveredID = model.hoveredMapPersonID,
                               let hovered = nodes.first(where: { $0.personID == hoveredID }) {
                                hoverHUD(for: hovered)
                            } else if let selectedID = model.person,
                                      let selected = nodes.first(where: { $0.personID == selectedID }) {
                                hoverHUD(for: selected)
                            }
                            Spacer()
                            mapLegend
                        }
                        .padding(12)
                    }
                    .allowsHitTesting(false)
                }
                .clipped()
            }
            .notifdexSurface(.inboxList)
        }
    }

    private func mapControlsBar(categories: [String], visibleCount: Int, overflowCount: Int) -> some View {
        HStack(spacing: 10) {
            Picker("Window", selection: $model.relationshipWindow) {
                ForEach(RelationshipActivityWindow.allCases) { window in
                    Text(window.shortLabel).tag(window)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(width: 170)
            .help("Activity window used to calculate communication frequency")

            Menu {
                ForEach(PeopleMapActivityFilter.allCases) { filter in
                    Button {
                        model.mapActivityFilter = filter
                    } label: {
                        if model.mapActivityFilter == filter {
                            Label(filter.rawValue, systemImage: "checkmark")
                        } else {
                            Text(filter.rawValue)
                        }
                    }
                }
            } label: {
                Label(model.mapActivityFilter.rawValue, systemImage: "line.3.horizontal.decrease.circle")
                    .font(.caption.weight(.medium))
            }
            .menuStyle(.borderlessButton)
            .fixedSize()

            if !categories.isEmpty {
                Menu {
                    Button {
                        model.mapCategoryFilter = nil
                    } label: {
                        if model.mapCategoryFilter == nil {
                            Label("All categories", systemImage: "checkmark")
                        } else {
                            Text("All categories")
                        }
                    }
                    Divider()
                    ForEach(categories, id: \.self) { category in
                        Button {
                            model.mapCategoryFilter = category
                        } label: {
                            if model.mapCategoryFilter == category {
                                Label(category, systemImage: "checkmark")
                            } else {
                                Text(category)
                            }
                        }
                    }
                } label: {
                    Label(model.mapCategoryFilter ?? "Category", systemImage: "tag")
                        .font(.caption.weight(.medium))
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
            }

            Spacer(minLength: 4)

            if overflowCount > 0 {
                Text("Showing \(visibleCount) (+\(overflowCount) more)")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            } else {
                Text("\(visibleCount) \(visibleCount == 1 ? "person" : "people")")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }

            HStack(spacing: 4) {
                Button {
                    model.mapZoom = max(0.65, model.mapZoom - 0.2)
                } label: {
                    Image(systemName: "minus.magnifyingglass")
                        .font(.system(size: 11))
                }
                .buttonStyle(.plain)
                .help("Zoom out")
                .accessibilityLabel("Zoom out")

                Button {
                    model.mapZoom = 1.0
                    model.mapOffset = .zero
                    model.mapDragStartOffset = .zero
                } label: {
                    Text("Reset")
                        .font(.caption2.weight(.medium))
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .help("Reset zoom and pan")

                Button {
                    model.mapZoom = min(2.2, model.mapZoom + 0.2)
                } label: {
                    Image(systemName: "plus.magnifyingglass")
                        .font(.system(size: 11))
                }
                .buttonStyle(.plain)
                .help("Zoom in")
                .accessibilityLabel("Zoom in")
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(Capsule().fill(tokens.subtleFill))
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .overlay(alignment: .bottom) {
            Rectangle().fill(tokens.hairline).frame(height: 0.5)
        }
    }

    private func mapNodeButton(
        positioned: PositionedRelationshipNode,
        accentColor: Color,
        isSelected: Bool,
        isHovered: Bool
    ) -> some View {
        let node = positioned.node
        let diameter = CGFloat(28.0 * positioned.nodeScale)
        let activeScale: CGFloat = isSelected ? 1.12 : (isHovered ? 1.08 : 1.0)

        return Button {
            model.person = node.personID
            model.selected = nil
        } label: {
            VStack(spacing: 3) {
                ZStack {
                    if isSelected {
                        Circle()
                            .fill(accentColor.opacity(0.22))
                            .frame(width: diameter + 10, height: diameter + 10)
                    }
                    PersonMonogram(
                        name: node.displayName,
                        size: diameter,
                        tokens: tokens,
                        prominent: isSelected || node.pinned
                    )
                    Circle()
                        .strokeBorder(
                            accentColor.opacity(isSelected ? 0.95 : 0.72),
                            style: node.isManualPlacement
                                ? StrokeStyle(lineWidth: isSelected ? 2.2 : 1.6, dash: [3, 2])
                                : StrokeStyle(lineWidth: isSelected ? 2.2 : 1.4)
                        )
                        .frame(width: diameter + 3, height: diameter + 3)

                    if node.pinned {
                        Image(systemName: "pin.fill")
                            .font(.system(size: 8, weight: .bold))
                            .foregroundStyle(tokens.accentText)
                            .padding(3)
                            .background(Circle().fill(tokens.accent))
                            .offset(x: diameter * 0.42, y: -diameter * 0.42)
                    }
                    if node.openFollowUpCount > 0 {
                        Circle()
                            .fill(Color.orange)
                            .frame(width: 7, height: 7)
                            .overlay(Circle().stroke(Color.white.opacity(0.8), lineWidth: 1))
                            .offset(x: -diameter * 0.42, y: -diameter * 0.42)
                    }
                }
                Text(node.displayName)
                    .font(.system(size: 10.5, weight: isSelected ? .semibold : .medium))
                    .foregroundStyle(Color.primary.opacity(isSelected ? 1.0 : 0.86))
                    .lineLimit(1)
                    .frame(maxWidth: 88)
                    .padding(.horizontal, 4)
                    .padding(.vertical, 1)
                    .background(
                        Capsule().fill(
                            isSelected
                                ? tokens.selectionFill
                                : (colorScheme == .dark ? Color.black.opacity(0.35) : Color.white.opacity(0.65))
                        )
                    )
            }
            .scaleEffect(activeScale)
            .animation(.easeOut(duration: 0.14), value: activeScale)
        }
        .buttonStyle(.plain)
        .onHover { inside in
            if inside {
                model.hoveredMapPersonID = node.personID
            } else if model.hoveredMapPersonID == node.personID {
                model.hoveredMapPersonID = nil
            }
        }
        .accessibilityLabel("\(node.displayName), \(node.effectiveRing.displayName), \(node.interactionCount) interactions")
    }

    private func hoverHUD(for node: RelationshipNode) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Text(node.displayName)
                    .font(.callout.weight(.semibold))
                if !node.category.isEmpty {
                    Text(node.category)
                        .font(.caption2.weight(.medium))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1)
                        .background(Capsule().fill(tokens.subtleFill))
                }
                if node.pinned {
                    Image(systemName: "pin.fill")
                        .font(.caption2)
                        .foregroundStyle(tokens.accent)
                }
            }
            HStack(spacing: 8) {
                Text("\(node.interactionCount) in \(model.relationshipWindow.shortLabel)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Label(node.trend.displayName, systemImage: node.trend.symbol)
                    .font(.caption)
                    .foregroundStyle(node.trend == .rising ? Color.green : (node.trend == .cooling ? Color.orange : .secondary))
                if let last = node.lastInteractionAt {
                    Text("· Last \(Date(timeIntervalSince1970: last).formatted(.relative(presentation: .named)))")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            HStack(spacing: 6) {
                Text(node.isManualPlacement
                     ? "Manual ring: \(node.effectiveRing.displayName) (activity: \(node.computedRing.shortLabel))"
                     : "Auto ring: \(node.computedRing.displayName)")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                if !node.topApps.isEmpty {
                    let apps = node.topApps.prefix(3).map { "\($0.app) (\($0.count))" }.joined(separator: ", ")
                    Text("· \(apps)")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .notifdexSurface(.card)
    }

    private var mapLegend: some View {
        HStack(spacing: 10) {
            Label("Closer = more active", systemImage: "circle.dotted")
            Label("Dashed = manual ring", systemImage: "circle.dashed")
            Label("Follow-up", systemImage: "circle.fill")
                .foregroundStyle(.orange)
        }
        .font(.caption2)
        .foregroundStyle(.secondary)
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .notifdexSurface(.card)
    }

    private var emptyOverlay: some View {
        VStack(spacing: 10) {
            if model.people.isEmpty {
                Text("No people in your network yet.")
                    .font(.headline)
                Text("Link notifications to people from Inbox or create a person card to map your relationships.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 300)
                Button("New Person") {
                    model.openNewPersonPopover(for: nil, inPeopleBar: true)
                }
                .buttonStyle(NotifdexGlassButtonStyle(emphasis: .prominent))
                .disabled(!ready || model.busy)
            } else {
                Text("No people match the current map filters.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                Button("Reset map filters") {
                    model.mapActivityFilter = .all
                    model.mapCategoryFilter = nil
                    model.workspaceID = nil
                    model.search = ""
                }
                .buttonStyle(NotifdexGlassButtonStyle(emphasis: .regular))
            }
        }
        .padding(20)
        .notifdexSurface(.card)
    }
}
#endif
