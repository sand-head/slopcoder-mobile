#if canImport(UIKit)
import SlopcoderCore
import SwiftUI

// The basic catalog's inputs. Each keeps what is being typed or dragged in its
// own view state — the row's hosted view is kept for as long as the row is in
// the transcript, so that survives scrolling — and writes every change through
// its binding at once: the core's data model is what a press sends, and what
// redraws everything that reads the same path. A value the agent changes while
// the input is not being edited replaces the draft.

/// Reports a focused input's span in its row, so the list can keep it in view.
private struct FocusReporting: ViewModifier {
    let focused: Bool
    @Environment(\.surfaceDriver) private var driver
    @State private var span: ClosedRange<Double>?

    func body(content: Content) -> some View {
        content
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(SurfaceRow.space)) } action: { rect in
                span = Double(rect.minY)...Double(max(rect.minY, rect.maxY))
                if focused { driver.focus(span) }
            }
            .onChange(of: focused) { _, now in driver.focus(now ? span : nil) }
    }
}

/// The label above an input, when it has one.
private struct InputLabel: View {
    let text: String

    var body: some View {
        if !text.isEmpty {
            Text(text)
                .font(AppFont.sansMedium(13))
                .foregroundStyle(Palette.foreground)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

private extension View {
    /// The box `AppField` draws, around any control.
    func fieldBox(invalid: Bool = false) -> some View {
        padding(.horizontal, 12)
            .frame(minHeight: 44)
            .background(Palette.card, in: RoundedRectangle(cornerRadius: Radius.md))
            .overlay(RoundedRectangle(cornerRadius: Radius.md).strokeBorder(invalid ? Palette.destructive : Palette.input, lineWidth: 1))
    }
}

// MARK: - TextField

struct SurfaceTextInput: View {
    let node: A2UINode
    @Environment(\.surfaceDriver) private var driver
    @State private var draft: String?
    @FocusState private var focused: Bool

    var body: some View {
        let bound = node.text("value")
        let writable = node.binding("value")?.writable ?? false
        let kind = SurfaceTextField.kind(node.string("variant"))
        let placeholder = node.text("placeholder")
        let text = Binding<String>(
            get: { draft ?? bound },
            set: { next in
                draft = next
                if writable { driver.write(node.id, .string(next)) }
            }
        )
        let invalid = node.validation?.isValid == false
        VStack(alignment: .leading, spacing: 4) {
            InputLabel(text: node.text("label"))
            Group {
                switch kind {
                case .shortText:
                    TextField(placeholder, text: text)
                case .longText:
                    TextField(placeholder, text: text, axis: .vertical).lineLimit(3...8).padding(.vertical, 10)
                case .number:
                    TextField(placeholder, text: text).keyboardType(.decimalPad)
                case .obscured:
                    SecureField(placeholder, text: text).textContentType(.password)
                }
            }
            .font(AppFont.sans(15))
            .foregroundStyle(Palette.foreground)
            .textInputAutocapitalization(kind == .longText ? .sentences : .never)
            .autocorrectionDisabled(kind != .longText)
            .focused($focused)
            .fieldBox(invalid: invalid)
            .modifier(FocusReporting(focused: focused))
            .accessibilityLabel(node.text("label").isEmpty ? placeholder : node.text("label"))
            CheckMessages(node: node)
        }
        .disabled(!driver.interactive || !writable)
        .onChange(of: bound) { _, now in
            if !focused || draft == now { draft = nil }
        }
    }
}

// MARK: - CheckBox

struct SurfaceCheckBox: View {
    let node: A2UINode
    @Environment(\.surfaceDriver) private var driver

    var body: some View {
        let on = node.bool("value") ?? false
        let writable = node.binding("value")?.writable ?? false
        VStack(alignment: .leading, spacing: 4) {
            Button { if writable { driver.write(node.id, .bool(!on)) } } label: {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Image(systemName: on ? "checkmark.square.fill" : "square")
                        .font(.system(size: 18))
                        .foregroundStyle(on ? Palette.primary : Palette.mutedForeground)
                    Text(node.text("label"))
                        .font(AppFont.sans(14))
                        .foregroundStyle(Palette.foreground)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                }
                .frame(minHeight: 36)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(node.text("label"))
            .accessibilityValue(on ? "Checked" : "Not checked")
            .accessibilityAddTraits(.isButton)
            CheckMessages(node: node)
        }
        .disabled(!driver.interactive || !writable)
    }
}

// MARK: - DateTimeInput

struct SurfaceDateInput: View {
    let node: A2UINode
    @Environment(\.surfaceDriver) private var driver

    var body: some View {
        let mode = SurfaceDates.mode(enableDate: node.bool("enableDate"), enableTime: node.bool("enableTime"))
        let writable = node.binding("value")?.writable ?? false
        let current = SurfaceDates.parse(node.text("value"))
        let lower = node.string("min").flatMap(SurfaceDates.parse) ?? .distantPast
        let upper = node.string("max").flatMap(SurfaceDates.parse) ?? .distantFuture
        let components: DatePickerComponents = switch mode {
        case .date: [.date]
        case .time: [.hourAndMinute]
        case .dateAndTime: [.date, .hourAndMinute]
        }
        VStack(alignment: .leading, spacing: 4) {
            InputLabel(text: node.text("label"))
            if let current {
                DatePicker(
                    node.text("label").isEmpty ? "Date" : node.text("label"),
                    selection: Binding(get: { current }, set: { if writable { driver.write(node.id, .string(SurfaceDates.format($0, mode))) } }),
                    in: min(lower, upper)...max(lower, upper),
                    displayedComponents: components
                )
                .labelsHidden()
                .environment(\.timeZone, mode == .dateAndTime ? .current : TimeZone(identifier: "UTC")!)
            } else {
                // Nothing chosen yet: a picker needs a date, so choosing starts at now.
                AppButton("Choose…", variant: .outline) {
                    if writable { driver.write(node.id, .string(SurfaceDates.format(Date(), mode))) }
                }
            }
            CheckMessages(node: node)
        }
        .disabled(!driver.interactive || !writable)
    }
}

// MARK: - ChoicePicker

struct SurfaceChoicePicker: View {
    let node: A2UINode
    @Environment(\.surfaceDriver) private var driver
    @State private var filter = ""

    var body: some View {
        let options = SurfaceChoices.options(node.json("options"))
        let selection = node.binding("value")?.stringListValue ?? []
        let exclusive = node.string("variant") == "mutuallyExclusive"
        let writable = node.binding("value")?.writable ?? false
        let shown = node.bool("filterable") == true ? SurfaceChoices.filter(options, filter) : options
        let choose = { (value: String) in
            guard writable else { return }
            driver.write(node.id, .array(SurfaceChoices.toggle(selection, value, exclusive: exclusive).map(JSONValue.string)))
        }
        VStack(alignment: .leading, spacing: 6) {
            InputLabel(text: node.text("label"))
            if node.bool("filterable") == true {
                AppField(placeholder: "Filter", text: $filter)
            }
            if node.string("displayStyle") == "chips" {
                FlowLayout(spacing: 6) {
                    ForEach(shown, id: \.value) { option in
                        let chosen = selection.contains(option.value)
                        Button { choose(option.value) } label: {
                            Text(option.label)
                                .font(AppFont.sans(13))
                                .foregroundStyle(chosen ? Palette.primary : Palette.foreground)
                                .padding(.horizontal, 10)
                                .frame(minHeight: 32)
                                .background(chosen ? Palette.primary.opacity(0.12) : Color.clear, in: Capsule())
                                .overlay(Capsule().strokeBorder(chosen ? Palette.primary : Palette.border, lineWidth: 1))
                                .contentShape(Capsule())
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(chosen ? [.isButton, .isSelected] : .isButton)
                    }
                }
            } else {
                ForEach(shown, id: \.value) { option in
                    let chosen = selection.contains(option.value)
                    Button { choose(option.value) } label: {
                        HStack(spacing: 8) {
                            Image(systemName: exclusive
                                ? (chosen ? "largecircle.fill.circle" : "circle")
                                : (chosen ? "checkmark.square.fill" : "square"))
                                .font(.system(size: 17))
                                .foregroundStyle(chosen ? Palette.primary : Palette.mutedForeground)
                            Text(option.label).font(AppFont.sans(14)).foregroundStyle(Palette.foreground)
                            Spacer(minLength: 0)
                        }
                        .frame(minHeight: 36)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(chosen ? [.isButton, .isSelected] : .isButton)
                }
            }
            CheckMessages(node: node)
        }
        .disabled(!driver.interactive || !writable)
    }
}

/// Children laid out left to right, wrapping onto new lines: chips.
struct FlowLayout: Layout {
    var spacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? .infinity
        var x: CGFloat = 0, y: CGFloat = 0, line: CGFloat = 0, widest: CGFloat = 0
        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > 0, x + size.width > width {
                y += line + spacing
                x = 0
                line = 0
            }
            x += size.width + spacing
            line = max(line, size.height)
            widest = max(widest, x - spacing)
        }
        return CGSize(width: min(widest, width), height: y + line)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX, y = bounds.minY, line: CGFloat = 0
        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > bounds.minX, x + size.width > bounds.maxX {
                y += line + spacing
                x = bounds.minX
                line = 0
            }
            subview.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
            x += size.width + spacing
            line = max(line, size.height)
        }
    }
}

// MARK: - Slider

struct SurfaceSliderInput: View {
    let node: A2UINode
    @Environment(\.surfaceDriver) private var driver
    @State private var dragging: Double?

    var body: some View {
        let track = SurfaceSlider.track(
            min: node.number("min"), max: node.number("max"), steps: node.number("steps").map { Int($0) }, value: node.number("value") ?? 0
        )
        let writable = node.binding("value")?.writable ?? false
        let value = Binding<Double>(
            get: { dragging ?? track.value },
            set: { next in
                dragging = next
                if writable { driver.write(node.id, .number(next)) }
            }
        )
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                InputLabel(text: node.text("label"))
                Spacer(minLength: 8)
                Mono(SurfaceSlider.label(dragging ?? track.value), size: 12, color: Palette.foreground)
            }
            Group {
                if let step = track.step {
                    Slider(value: value, in: track.lower...track.upper, step: step) { editing in if !editing { dragging = nil } }
                } else {
                    Slider(value: value, in: track.lower...track.upper) { editing in if !editing { dragging = nil } }
                }
            }
            .tint(Palette.primary)
            .accessibilityLabel(node.text("label"))
            .accessibilityValue(SurfaceSlider.label(dragging ?? track.value))
            CheckMessages(node: node)
        }
        .disabled(!driver.interactive || !writable)
    }
}
#endif
