#if canImport(UIKit)
import SlopcoderCore
import SwiftUI

/// One node of a resolved surface, as its basic-catalog component draws.
///
/// Everything here is agent-authored: a type this build does not know, a node
/// waiting for its definition, a binding that failed, a cycle — each draws a
/// quiet stand-in, and a value of the wrong shape reads as empty. Nothing in a
/// surface can stop the row it is in from drawing.
struct A2UINodeView: View {
    let id: A2UINodeID
    let tree: A2UIResolvedSurface
    /// Inside a tool card the card spaces its blocks; elsewhere each leaf
    /// carries the guide's margin.
    @Environment(\.insideToolCard) private var insideToolCard

    var body: some View {
        if let node = tree.nodes[id] {
            // `hidden` hides it from assistive technology only; it still draws.
            component(node)
                .padding(SurfaceLayout.carriesMargin(node.type) && !insideToolCard && node.type != "ToolCard" ? SurfaceLayout.leafMargin : 0)
                .modifier(SurfaceAccessibilityModifier(attributes: SurfaceAccessibility(node)))
        }
    }

    @ViewBuilder private func component(_ node: A2UINode) -> some View {
        switch node.state {
        case .pending:
            Placeholder(text: "…", label: "Still arriving")
        case .cyclic:
            Placeholder(text: "⟲ \(node.componentId)", label: "Not drawn: it contains itself")
        case .unknownType:
            Placeholder(text: node.type.map { "[\($0)]" } ?? "[?]", label: "A component this app does not draw")
        case .resolved:
            known(node)
        }
    }

    @ViewBuilder private func known(_ node: A2UINode) -> some View {
        if node.isTranscriptComponent {
            TranscriptComponent(node: node, tree: tree)
        } else {
            basic(node)
        }
    }

    @ViewBuilder private func basic(_ node: A2UINode) -> some View {
        switch node.type {
        case "Text": SurfaceText(node: node)
        case "Image": SurfaceImage(node: node)
        case "Icon": SurfaceIcon(node: node)
        case "Video": SurfaceVideo(node: node)
        case "AudioPlayer": SurfaceAudio(node: node)
        case "Row": SurfaceRowStack(node: node, tree: tree)
        case "Column": SurfaceColumn(node: node, tree: tree)
        case "List": SurfaceList(node: node, tree: tree)
        case "Card": SurfaceCard(node: node, tree: tree)
        case "Tabs": SurfaceTabs(node: node, tree: tree)
        case "Divider": SurfaceDivider(node: node)
        case "Modal": SurfaceModal(node: node, tree: tree)
        case "Button": SurfaceButton(node: node, tree: tree)
        case "TextField": SurfaceTextInput(node: node)
        case "CheckBox": SurfaceCheckBox(node: node)
        case "DateTimeInput": SurfaceDateInput(node: node)
        case "ChoicePicker": SurfaceChoicePicker(node: node)
        case "Slider": SurfaceSliderInput(node: node)
        default:
            // A catalog this build knows but does not draw: its children.
            SurfaceColumn(node: node, tree: tree)
        }
    }
}

/// A node's `@accessibility`: explicit values win over what the view infers.
private struct SurfaceAccessibilityModifier: ViewModifier {
    let attributes: SurfaceAccessibility

    func body(content: Content) -> some View {
        if attributes.hidden {
            content.accessibilityHidden(true)
        } else {
            content
                .modifier(OptionalLabel(label: attributes.label))
                .modifier(OptionalHint(hint: attributes.description))
                .accessibilityAddTraits(attributes.live == .off ? [] : .updatesFrequently)
        }
    }
}

private struct OptionalLabel: ViewModifier {
    let label: String?
    func body(content: Content) -> some View {
        if let label { content.accessibilityLabel(label) } else { content }
    }
}

private struct OptionalHint: ViewModifier {
    let hint: String?
    func body(content: Content) -> some View {
        if let hint { content.accessibilityHint(hint) } else { content }
    }
}

/// A node that cannot be drawn yet, or at all: small, muted, never an error.
struct Placeholder: View {
    let text: String
    let label: String

    var body: some View {
        Text(text)
            .font(AppFont.mono(11))
            .foregroundStyle(Palette.mutedForeground)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(Palette.muted.opacity(0.35), in: RoundedRectangle(cornerRadius: Radius.sm))
            .accessibilityLabel(label)
    }
}

// MARK: - reading a node

extension A2UINode {
    func value(_ name: String) -> A2UIValue? { prop(name) }

    /// A property as text, coerced as `formatString` interpolates.
    func text(_ name: String) -> String {
        switch prop(name) {
        case .binding(let binding)?: return binding.textValue
        case .literal(let literal)?: return A2UINumberText.interpolated(literal)
        default: return ""
        }
    }

    func string(_ name: String) -> String? {
        switch prop(name) {
        case .literal(.string(let text))?: return text
        case .binding(let binding)?: return binding.value?.string
        default: return nil
        }
    }

    func number(_ name: String) -> Double? {
        switch prop(name) {
        case .literal(let literal)?: return literal.double
        case .binding(let binding)?: return binding.value == nil ? nil : binding.numberValue
        default: return nil
        }
    }

    func bool(_ name: String) -> Bool? {
        switch prop(name) {
        case .literal(.bool(let flag))?: return flag
        case .binding(let binding)?: return binding.value == nil ? nil : binding.boolValue
        default: return nil
        }
    }

    func binding(_ name: String) -> A2UIBindingValue? {
        if case .binding(let binding)? = prop(name) { return binding }
        return nil
    }

    /// A property's value as JSON, child references as `{"@node"}`.
    func json(_ name: String) -> JSONValue? {
        prop(name).map { A2UIValue.flattened($0, positions: [:]) }
    }

    func child(_ name: String) -> A2UINodeID? {
        if case .child(let id)? = prop(name) { return id }
        return nil
    }

    func children(_ name: String = "children") -> [A2UINodeID] {
        switch prop(name) {
        case .children(let ids, _)?: return ids
        case .child(let id)?: return [id]
        default: return []
        }
    }

    /// Whether the agent's value for the property could not be worked out.
    func failed(_ name: String) -> Bool { binding(name)?.errorCode != nil }

    var weight: Double? { number("weight") }
}

// MARK: - text, icons, dividers

struct SurfaceText: View {
    let node: A2UINode
    @Environment(\.surfaceInline) private var inline
    @Environment(\.connectorSurface) private var connector

    var body: some View {
        let text = node.text("text")
        let caption = node.string("variant") == "caption"
        let fromConnector = connector != nil
        if node.failed("text") {
            Placeholder(text: "—", label: "Text that could not be worked out")
        } else if inline {
            // Inside a button: one run, in the colour the button gives it.
            Text(Self.inlineMarkdown(text, connector: fromConnector, font: AppFont.sansMedium(caption ? 12 : 14)))
                .font(AppFont.sansMedium(caption ? 12 : 14))
        } else if caption {
            Text(Self.inlineMarkdown(text, connector: fromConnector, font: AppFont.sans(Reading.captionSize, relativeTo: .caption)))
                .font(AppFont.sans(Reading.captionSize, relativeTo: .caption))
                .foregroundStyle(Palette.mutedForeground)
                .fixedSize(horizontal: false, vertical: true)
        } else if !text.isEmpty {
            Prose(text, size: .small, connector: fromConnector)
        }
    }

    /// One run. A connector's text is parsed by our own parser and restricted
    /// (`ConnectorMarkdown`); the system's markdown would make any link a link.
    static func inlineMarkdown(_ text: String, connector: Bool, font: Font) -> AttributedString {
        guard connector else { return inlineMarkdown(text) }
        return Inlines.attributed(ConnectorMarkdown.inlines(text), font: font, mono: 12, mentions: [])
    }

    static func inlineMarkdown(_ text: String) -> AttributedString {
        (try? AttributedString(markdown: text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
            ?? AttributedString(text)
    }
}

struct SurfaceIcon: View {
    let node: A2UINode

    var body: some View {
        let name = node.string("name") ?? ""
        if let symbol = SurfaceIcons.symbol(name) {
            Image(systemName: symbol)
                .font(.system(size: 18))
                .frame(width: 24, height: 24)
                .accessibilityLabel(name)
        } else {
            // An `svgPath` icon, or a name the catalog does not have.
            Image(systemName: "square.dashed")
                .font(.system(size: 18))
                .foregroundStyle(Palette.mutedForeground)
                .frame(width: 24, height: 24)
                .accessibilityHidden(true)
        }
    }
}

struct SurfaceDivider: View {
    let node: A2UINode

    var body: some View {
        if node.string("axis") == "vertical" {
            Palette.border.frame(width: 1).frame(minHeight: 16, maxHeight: 40)
        } else {
            Palette.border.frame(height: 1).frame(maxWidth: .infinity)
        }
    }
}

// MARK: - layout

/// Spacers that place a stack's children for a `justify` value.
private enum Justify {
    case start, center, end, between, around, evenly

    init(_ raw: String?) {
        switch raw {
        case "center": self = .center
        case "end": self = .end
        case "spaceBetween": self = .between
        case "spaceAround": self = .around
        case "spaceEvenly": self = .evenly
        default: self = .start
        }
    }

    var leading: Bool { self == .center || self == .end || self == .around || self == .evenly }
    var trailing: Bool { self == .center || self == .start || self == .around || self == .evenly }
    var between: Bool { self == .between || self == .around || self == .evenly }
}

struct SurfaceRowStack: View {
    let node: A2UINode
    let tree: A2UIResolvedSurface

    var body: some View {
        let justify = Justify(node.string("justify"))
        let alignment: VerticalAlignment = switch node.string("align") {
        case "start": .top
        case "end": .bottom
        default: .center
        }
        let children = node.children()
        HStack(alignment: alignment, spacing: 0) {
            if justify.leading, justify != .start { Spacer(minLength: 0) }
            ForEach(Array(children.enumerated()), id: \.element) { index, child in
                if index > 0, justify.between { Spacer(minLength: 0) }
                weighted(child)
            }
            if justify.trailing, justify != .end, node.string("justify") != nil { Spacer(minLength: 0) }
        }
        .frame(maxWidth: .infinity, alignment: justify == .end ? .trailing : justify == .center ? .center : .leading)
    }

    @ViewBuilder private func weighted(_ child: A2UINodeID) -> some View {
        if let weight = tree.nodes[child]?.weight, weight > 0 {
            A2UINodeView(id: child, tree: tree).frame(maxWidth: .infinity, alignment: .leading).layoutPriority(weight)
        } else {
            A2UINodeView(id: child, tree: tree)
        }
    }
}

struct SurfaceColumn: View {
    let node: A2UINode
    let tree: A2UIResolvedSurface

    var body: some View {
        let align = node.string("align")
        let alignment: HorizontalAlignment = switch align {
        case "center": .center
        case "end": .trailing
        default: .leading
        }
        let frameAlignment: Alignment = switch align {
        case "center": .center
        case "end": .trailing
        default: .leading
        }
        VStack(alignment: alignment, spacing: 0) {
            ForEach(node.children(), id: \.self) { child in
                if align == "stretch" || align == nil {
                    A2UINodeView(id: child, tree: tree).frame(maxWidth: .infinity, alignment: .leading)
                } else {
                    A2UINodeView(id: child, tree: tree)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: frameAlignment)
    }
}

/// A scrolling list. Vertically, it scrolls inside its row only past
/// `SurfaceLayout.listMaxHeight`: a row is laid out at its full height, so an
/// uncapped scroll view in it would either take all of it or none.
struct SurfaceList: View {
    let node: A2UINode
    let tree: A2UIResolvedSurface

    var body: some View {
        let children = node.children()
        if node.string("direction") == "horizontal" {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(alignment: .top, spacing: 0) {
                    ForEach(children, id: \.self) { child in
                        A2UINodeView(id: child, tree: tree).frame(maxWidth: 280)
                    }
                }
            }
        } else {
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(children, id: \.self) { child in
                        A2UINodeView(id: child, tree: tree).frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }
            .frame(maxHeight: SurfaceLayout.listMaxHeight)
            .fixedSize(horizontal: false, vertical: true)
            .scrollBounceBehavior(.basedOnSize)
        }
    }
}

struct SurfaceCard: View {
    let node: A2UINode
    let tree: A2UIResolvedSurface

    var body: some View {
        Card(padding: 8) {
            ForEach(node.children("child"), id: \.self) { child in
                A2UINodeView(id: child, tree: tree)
            }
        }
    }
}

struct SurfaceTabs: View {
    let node: A2UINode
    let tree: A2UIResolvedSurface
    @State private var selected = 0

    private var tabs: [(title: String, child: A2UINodeID?)] {
        guard case .list(let items)? = node.prop("tabs") else { return [] }
        return items.map { item in
            guard case .object(let fields) = item else { return ("", nil) }
            var title = ""
            var child: A2UINodeID?
            for field in fields {
                switch (field.name, field.value) {
                case ("title", .binding(let binding)): title = binding.textValue
                case ("title", .literal(let literal)): title = A2UINumberText.interpolated(literal)
                case ("child", .child(let id)): child = id
                default: break
                }
            }
            return (title, child)
        }
    }

    var body: some View {
        let tabs = self.tabs
        let current = tabs.indices.contains(selected) ? selected : 0
        VStack(alignment: .leading, spacing: 8) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 4) {
                    ForEach(Array(tabs.enumerated()), id: \.offset) { index, tab in
                        Button { selected = index } label: {
                            Text(tab.title.isEmpty ? "Tab \(index + 1)" : tab.title)
                                .font(index == current ? AppFont.sansMedium(13) : AppFont.sans(13))
                                .foregroundStyle(index == current ? Palette.foreground : Palette.mutedForeground)
                                .padding(.horizontal, 10)
                                .frame(minHeight: 36)
                                .overlay(alignment: .bottom) {
                                    (index == current ? Palette.primary : Color.clear).frame(height: 2)
                                }
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(index == current ? [.isSelected, .isButton] : .isButton)
                    }
                }
            }
            .topBorder()
            if tabs.indices.contains(current), let child = tabs[current].child {
                A2UINodeView(id: child, tree: tree)
            }
        }
    }
}

/// A trigger that opens its content in a sheet. The trigger's own action is
/// not run: the modal takes the tap (implementation guide, Modal).
struct SurfaceModal: View {
    let node: A2UINode
    let tree: A2UIResolvedSurface
    @State private var open = false

    var body: some View {
        Button { open = true } label: {
            Group {
                if let trigger = node.child("trigger") {
                    A2UINodeView(id: trigger, tree: tree).allowsHitTesting(false)
                } else {
                    Placeholder(text: "Open", label: "Open")
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .sheet(isPresented: $open) {
            AppSheet(title: "", detents: [.medium, .large]) {
                if let content = node.child("content") { A2UINodeView(id: content, tree: tree) }
            }
        }
    }
}

// MARK: - buttons

struct SurfaceButton: View {
    let node: A2UINode
    let tree: A2UIResolvedSurface
    @Environment(\.surfaceDriver) private var driver

    var body: some View {
        let variant = node.string("variant") ?? "default"
        // A button whose checks fail is disabled; so is one that cannot send.
        let valid = node.validation?.isValid ?? true
        let enabled = driver.interactive && valid && node.prop("action") != nil
        let foreground: Color = variant == "primary" ? Palette.primaryForeground : variant == "borderless" ? Palette.primary : Palette.foreground
        VStack(alignment: .leading, spacing: 4) {
            Button { driver.press(node.id) } label: {
                HStack(spacing: 6) {
                    if driver.sending { ProgressView().controlSize(.small).tint(foreground) }
                    ForEach(node.children("child"), id: \.self) { child in
                        A2UINodeView(id: child, tree: tree)
                    }
                }
                .environment(\.surfaceInline, true)
                .foregroundStyle(foreground)
                .padding(.horizontal, variant == "borderless" ? 2 : 14)
                .padding(.vertical, variant == "borderless" ? 4 : 8)
                .frame(minWidth: variant == "borderless" ? 0 : 64, minHeight: 40)
                .background(variant == "primary" ? Palette.primary : Color.clear, in: RoundedRectangle(cornerRadius: Radius.md))
                .overlay(RoundedRectangle(cornerRadius: Radius.md).strokeBorder(Palette.border, lineWidth: variant == "default" ? 1 : 0))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(!enabled)
            .opacity(enabled ? 1 : 0.45)
            .accessibilityAddTraits(.isButton)
            CheckMessages(node: node)
        }
    }
}

/// A component's failing checks, under it.
struct CheckMessages: View {
    let node: A2UINode

    var body: some View {
        let messages = node.validation?.results.compactMap { $0["message"].string }.filter { !$0.isEmpty } ?? []
        ForEach(Array(messages.enumerated()), id: \.offset) { _, message in
            Text(message)
                .font(AppFont.sans(12, relativeTo: .caption))
                .foregroundStyle(node.validation?.isValid == false ? Palette.destructive : Palette.warning)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}
#endif
