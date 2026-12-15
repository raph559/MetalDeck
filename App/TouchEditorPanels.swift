import SwiftUI

// The editor's colours, those of quick settings: a nearly opaque night panel, white titles, grey notes, the blue of a
// choice.
private enum EditorLook {
    static let panel = Color(hex: 0x0c111a, opacity: 0.95)
    static let rim = Color(hex: 0xbed7d7, opacity: 0.14)
    static let well = Color.white.opacity(0.095)
    static let note = Color(hex: 0xa0a4af)
    static let lit = Color(hex: 0x2f8cf0)
    static let ring = Color(hex: 0x279dff)
}

// What the bar shows: where the layout is kept, what can be done to it, or a question before Reset or Cancel acts.
// Plain values, so the editor measures the bar as it is drawn before it frames it.
struct EditorBarState: Equatable {
    var overGame: Bool
    var forGame: Bool
    var title: String
    var gameName: String?
    var adding: Bool
    var ask: TouchEditorModel.Ask?
    var fallbackName: String

    @MainActor
    init(_ model: TouchEditorModel) {
        overGame = model.overGame
        forGame = model.forGame
        // From Settings the bar names what is edited: a family's default, or a game's own layout.
        title = !model.overGame && model.forGame ? model.gameName ?? model.family.title : model.family.title
        gameName = model.gameName
        adding = model.adding
        ask = model.ask
        fallbackName = model.fallbackName
    }
}

enum EditorBarAction {
    case scope(Bool), add, reset, cancel, done, confirm, keep
}

// Short of room, the title or the question gives way first; the buttons keep their size.
struct TouchEditorBar: View {
    let state: EditorBarState
    let metrics: EditorMetrics
    let act: (EditorBarAction) -> Void

    var body: some View {
        let m = metrics
        HStack(spacing: m.size(6)) {
            if let ask = state.ask {
                question(ask)
                    .transition(.opacity)
            } else {
                tools
                    .transition(.opacity)
            }
        }
        .padding(m.barPadding)
        .frame(height: m.barHeight)
        .background(Capsule().fill(EditorLook.panel))
        .overlay(Capsule().strokeBorder(EditorLook.rim, lineWidth: 1))
        .animation(.easeInOut(duration: 0.18), value: state.ask)
        .foregroundStyle(.white)
    }

    // Over a game the layout is kept for the game alone or for every game of its family; from Settings, for what was
    // opened there.
    @ViewBuilder
    private var tools: some View {
        let m = metrics
        // The bar is dragged by any part of it; the grip says so.
        Image(systemName: "line.3.horizontal")
            .font(.system(size: m.size(15), weight: .semibold))
            .foregroundStyle(Color.white.opacity(0.4))
            .padding(.leading, m.size(6))
            .accessibilityHidden(true)
        if state.overGame {
            Chips(titles: ["This game", "All games"], chosen: state.forGame ? 0 : 1, metrics: m) { act(.scope($0 == 0)) }
                .accessibilityLabel("Keep for")
                .accessibilityValue(state.forGame ? state.gameName ?? "This game" : state.title)
        } else {
            Text(state.title)
                .font(.system(size: m.titleFont, weight: .semibold))
                .lineLimit(1)
                .padding(.horizontal, m.size(12))
                .layoutPriority(-1)
        }
        Divider().frame(height: m.size(24)).overlay(Color.white.opacity(0.12))
        EditorButton(symbol: "plus", title: nil, lit: state.adding, metrics: m) { act(.add) }
            .accessibilityLabel("Add a control")
        EditorButton(symbol: "arrow.counterclockwise", title: nil, metrics: m) { act(.reset) }
            .accessibilityLabel("Reset")
        Divider().frame(height: m.size(24)).overlay(Color.white.opacity(0.12))
        EditorButton(symbol: "xmark", title: nil, metrics: m) { act(.cancel) }
            .accessibilityLabel("Cancel")
        EditorButton(symbol: "checkmark", title: "Done", lit: true, metrics: m) { act(.done) }
    }

    @ViewBuilder
    private func question(_ ask: TouchEditorModel.Ask) -> some View {
        let m = metrics
        Text(ask == .reset ? "Go back to \(state.fallbackName)?" : "Leave without keeping your changes?")
            .font(.system(size: m.textFont, weight: .semibold))
            .lineLimit(1)
            .padding(.horizontal, m.size(12))
            .layoutPriority(-1)
        EditorButton(symbol: ask == .reset ? "arrow.counterclockwise" : "trash", title: ask == .reset ? "Reset" : "Discard",
                     lit: true, metrics: m) { act(.confirm) }
        EditorButton(symbol: "arrow.uturn.backward", title: "Keep", metrics: m) { act(.keep) }
    }
}

// The panel of the control picked, filling the frame the editor gives it.
struct PanelRoot: View {
    @ObservedObject var model: TouchEditorModel
    let metrics: EditorMetrics

    var body: some View {
        Group {
            if let control = model.control {
                ControlPanel(model: model, control: control, metrics: metrics)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .foregroundStyle(.white)
    }
}

private struct EditorButton: View {
    let symbol: String
    let title: String?
    var lit = false
    let metrics: EditorMetrics
    let action: () -> Void

    var body: some View {
        let m = metrics
        Button(action: action) {
            HStack(spacing: m.size(6)) {
                Image(systemName: symbol).font(.system(size: m.iconFont, weight: .bold))
                if let title { Text(title).font(.system(size: m.textFont, weight: .semibold)) }
            }
            .padding(.horizontal, title == nil ? 0 : m.size(14))
            .frame(minWidth: m.button)
            .frame(height: m.button)
            .background(Capsule().fill(lit ? EditorLook.lit : Color.white.opacity(0.07)))
            .contentShape(Capsule())
        }
        .buttonStyle(PressStyle())
    }
}

// Choices side by side, the one taken lit; the light glides to the next one taken. Each choice takes a finger over
// the whole height of the row of choices.
private struct Chips: View {
    let titles: [String]
    let chosen: Int
    let metrics: EditorMetrics
    let pick: (Int) -> Void
    @Namespace private var light
    @Environment(\.accessibilityReduceMotion) private var calm

    var body: some View {
        let m = metrics, inset = m.size(3)
        HStack(spacing: m.size(2)) {
            ForEach(titles.indices, id: \.self) { index in
                Button {
                    if index != chosen { pick(index) }
                } label: {
                    Text(titles[index])
                        .font(.system(size: m.chipFont, weight: .semibold))
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                        .padding(.horizontal, m.size(12))
                        .frame(height: m.chip - 2 * inset)
                        .background {
                            if index == chosen {
                                Capsule().fill(EditorLook.lit).matchedGeometryEffect(id: "light", in: light)
                            }
                        }
                        .foregroundStyle(index == chosen ? .white : Color.white.opacity(0.72))
                        .padding(.vertical, inset)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(index == chosen ? .isSelected : [])
            }
        }
        .padding(.horizontal, inset)
        .background(Capsule().fill(Color.white.opacity(0.07)))
        .animation(calm ? .easeOut(duration: 0.15) : .spring(response: 0.3, dampingFraction: 0.82), value: chosen)
    }
}

// A control to add, put in the middle and picked at once.
struct AddPalette: View {
    let metrics: EditorMetrics
    let add: (TouchAddition) -> Void

    var body: some View {
        let m = metrics
        HStack(spacing: m.size(8)) {
            ForEach(TouchAddition.allCases, id: \.self) { addition in
                Button { add(addition) } label: {
                    VStack(spacing: m.size(6)) {
                        Image(systemName: symbol(addition)).font(.system(size: m.tileIconFont, weight: .semibold))
                        Text(addition.title).font(.system(size: m.noteFont, weight: .semibold))
                    }
                    .frame(width: m.tileWidth, height: m.tileHeight)
                    .background(RoundedRectangle(cornerRadius: m.size(14), style: .continuous)
                        .fill(Color.white.opacity(0.07)))
                    .contentShape(Rectangle())
                }
                .buttonStyle(PressStyle())
            }
        }
        .padding(m.size(10))
        .background(RoundedRectangle(cornerRadius: m.corner, style: .continuous).fill(EditorLook.panel))
        .overlay(RoundedRectangle(cornerRadius: m.corner, style: .continuous).strokeBorder(EditorLook.rim, lineWidth: 1))
        .fixedSize()
        .foregroundStyle(.white)
    }

    private func symbol(_ addition: TouchAddition) -> String {
        switch addition {
        case .button: return "a.circle.fill"
        case .trigger: return "lt.rectangle.roundedtop.fill"
        case .stick: return "l.joystick.fill"
        case .dpad: return "dpad.fill"
        case .keyboard: return "keyboard"
        }
    }
}

// The control picked: what it does and its values, or the list of what it can press.
private struct ControlPanel: View {
    @ObservedObject var model: TouchEditorModel
    let control: TouchControl
    let metrics: EditorMetrics
    @Environment(\.accessibilityReduceMotion) private var calm

    var body: some View {
        let m = metrics
        VStack(alignment: .leading, spacing: 0) {
            header
            ScrollViewReader { proxy in
                ScrollView(.vertical, showsIndicators: false) {
                    ZStack {
                        if let slot = model.slot {
                            OutputList(model: model, slot: slot, metrics: m)
                                .transition(calm ? .opacity : .opacity.combined(with: .offset(x: 30)))
                        } else {
                            rows { typed in
                                // Once the number pad is up, the row being typed in comes above it.
                                DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                                    withAnimation(.easeInOut(duration: 0.25)) { proxy.scrollTo(typed, anchor: .bottom) }
                                }
                            }
                            .transition(calm ? .opacity : .opacity.combined(with: .offset(x: -30)))
                        }
                    }
                    .padding(.horizontal, m.panelPadding)
                    .padding(.bottom, m.panelPadding)
                }
            }
        }
        .background(RoundedRectangle(cornerRadius: m.corner, style: .continuous).fill(EditorLook.panel))
        .overlay(RoundedRectangle(cornerRadius: m.corner, style: .continuous).strokeBorder(EditorLook.rim, lineWidth: 1))
        .animation(calm ? .easeOut(duration: 0.15) : .spring(response: 0.3, dampingFraction: 0.86), value: model.slot)
    }

    private var header: some View {
        let m = metrics
        return HStack(spacing: m.size(6)) {
            if model.slot != nil {
                RoundButton(symbol: "chevron.left", metrics: m) {
                    model.slot = nil
                    Feedback.play(.back)
                }
                .accessibilityLabel("Back")
            }
            VStack(alignment: .leading, spacing: m.size(2)) {
                Text(model.slot.map(slotTitle) ?? control.kind.title)
                    .font(.system(size: m.headerFont, weight: .bold))
                Text(subtitle)
                    .font(.system(size: m.noteFont))
                    .foregroundStyle(EditorLook.note)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
            if model.slot == nil {
                RoundButton(symbol: "trash", tint: Color(hex: 0xff6f6f), metrics: m) { model.removeSelected() }
                    .accessibilityLabel("Remove")
            }
            RoundButton(symbol: "xmark", metrics: m) {
                model.selected = nil
                Feedback.play(.back)
            }
            .accessibilityLabel("Close")
        }
        .padding(.leading, m.panelPadding)
        .padding(.trailing, m.size(6))
        .padding(.vertical, m.size(6))
    }

    private var subtitle: String {
        switch control.kind {
        case .button, .trigger: return outputsTitle(control.outputs)
        case .stick: return "Moves the \(control.target.title.lowercased())"
        case .dpad: return ArmsMapping(control.arms).title
        }
    }

    private func slotTitle(_ slot: TouchEditorModel.Slot) -> String {
        let directions = ["Up", "Down", "Left", "Right"]
        switch slot {
        case .outputs: return "Presses"
        case .click: return "Double tap"
        case .key(let index): return "\(directions[index]) key"
        case .arm(let index): return "\(directions[index]) arm"
        }
    }

    @ViewBuilder
    private func rows(typing: @escaping (TouchValue) -> Void) -> some View {
        let m = metrics
        VStack(alignment: .leading, spacing: m.size(14)) {
            switch control.kind {
            case .button, .trigger:
                LinkRow(title: "Presses", value: outputsLabel(control.outputs), metrics: m) { open(.outputs) }
            case .stick:
                Labeled("Moves", metrics: m) {
                    WrapChips(titles: StickTarget.allCases.map(\.title),
                              chosen: StickTarget.allCases.firstIndex(of: control.target) ?? 0, metrics: m) {
                        model.setTarget(StickTarget.allCases[$0])
                        Feedback.play(.move)
                    }
                }
                if control.target == .keys {
                    ForEach(0..<4, id: \.self) { index in
                        LinkRow(title: ["Up", "Down", "Left", "Right"][index],
                                value: control.keys.indices.contains(index) ? guestKey(control.keys[index])?.label ?? "?" : "?",
                                metrics: m) {
                            open(.key(index))
                        }
                    }
                }
                Labeled("Mode", metrics: m) {
                    Chips(titles: StickMode.allCases.map(\.title),
                          chosen: StickMode.allCases.firstIndex(of: control.mode) ?? 0, metrics: m) {
                        model.setMode(StickMode.allCases[$0])
                        Feedback.play(.move)
                    }
                }
                LinkRow(title: "Double tap", value: control.outputs.isEmpty ? "Nothing" : outputsLabel(control.outputs),
                        metrics: m) {
                    open(.click)
                }
            case .dpad:
                let mapping = ArmsMapping(control.arms)
                Labeled("Arms press", metrics: m) {
                    WrapChips(titles: ArmsMapping.allCases.map(\.title),
                              chosen: ArmsMapping.allCases.firstIndex(of: mapping) ?? 0, metrics: m) { index in
                        let chosen = ArmsMapping.allCases[index]
                        if chosen == .own { open(.arm(0)) } else { model.setArms(chosen) }
                        Feedback.play(.move)
                    }
                }
                if mapping == .own {
                    ForEach(0..<4, id: \.self) { index in
                        LinkRow(title: ["Up", "Down", "Left", "Right"][index],
                                value: control.arms.indices.contains(index) ? outputsLabel(control.arms[index]) : "?",
                                metrics: m) {
                            open(.arm(index))
                        }
                    }
                }
            }
            ForEach(touchValues(for: control), id: \.self) { value in
                TouchValueRow(value: value, current: value.value(of: control), metrics: m, set: { model.set(value, $0) },
                              typing: { typing(value) })
                    .id(value)
            }
            Text(note)
                .font(.system(size: m.noteFont))
                .foregroundStyle(EditorLook.note)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var note: String {
        switch control.kind {
        case .button: return "Drag it to move it; the round handle or a pinch resizes it. A finger sliding onto another button presses that one."
        case .trigger: return "With travel, the trigger pulls further as the finger goes down it; at 0 a touch pulls it all the way."
        case .stick: return stickNote
        case .dpad: return "Between two arms, the d-pad presses both."
        }
    }

    private var stickNote: String {
        switch control.mode {
        case .fixed: return "Double tap the stick and hold to press its click."
        case .floating: return "A floating stick starts where the finger lands in its area."
        case .swipe:
            if !control.swipes { return "On keys or the d-pad, a swipe stick floats." }
            return control.target == .mouse ? "A swipe in its area moves the mouse with the finger."
                : "A swipe in its area tilts the stick with the finger's speed; it centres when the finger stops."
        }
    }

    private func open(_ slot: TouchEditorModel.Slot) {
        model.slot = slot
        Feedback.play(.select)
    }
}

// A round button: its circle drawn at the screen's scale, its target never under 44 points.
private struct RoundButton: View {
    let symbol: String
    var tint = Color.white
    let metrics: EditorMetrics
    let action: () -> Void

    var body: some View {
        let m = metrics
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: m.iconFont, weight: .bold))
                .foregroundStyle(tint)
                .frame(width: m.roundDrawn, height: m.roundDrawn)
                .background(Circle().fill(Color.white.opacity(0.08)))
                .frame(width: m.roundButton, height: m.roundButton)
                .contentShape(Rectangle())
        }
        .buttonStyle(PressStyle())
    }
}

private struct Labeled<Content: View>: View {
    let title: String
    let metrics: EditorMetrics
    let content: Content

    init(_ title: String, metrics: EditorMetrics, @ViewBuilder content: () -> Content) {
        self.title = title
        self.metrics = metrics
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: metrics.size(8)) {
            Text(title).font(.system(size: metrics.textFont, weight: .semibold))
            content
        }
    }
}

// A row that opens a list: its title, and what it is set to.
private struct LinkRow: View {
    let title: String
    let value: String
    let metrics: EditorMetrics
    let action: () -> Void

    var body: some View {
        let m = metrics
        Button(action: action) {
            HStack(spacing: m.size(8)) {
                Text(title).font(.system(size: m.textFont, weight: .semibold))
                Spacer(minLength: m.size(8))
                Text(value)
                    .font(.system(size: m.textFont, weight: .semibold))
                    .foregroundStyle(Color.white.opacity(0.8))
                    .lineLimit(1)
                Image(systemName: "chevron.right")
                    .font(.system(size: m.noteFont, weight: .bold))
                    .foregroundStyle(EditorLook.note)
            }
            .padding(.horizontal, m.size(12))
            .frame(height: m.row)
            .background(RoundedRectangle(cornerRadius: m.size(12), style: .continuous).fill(EditorLook.well))
            .contentShape(Rectangle())
        }
        .buttonStyle(PressStyle())
    }
}

// Choices that wrap onto more lines, for a panel too narrow to hold them in one.
private struct WrapChips: View {
    let titles: [String]
    let chosen: Int
    let metrics: EditorMetrics
    let pick: (Int) -> Void

    var body: some View {
        let m = metrics
        LazyVGrid(columns: [GridItem(.adaptive(minimum: m.size(84)), spacing: m.size(6))], alignment: .leading,
                  spacing: m.size(6)) {
            ForEach(titles.indices, id: \.self) { index in
                Button {
                    if index != chosen { pick(index) }
                } label: {
                    Text(titles[index])
                        .font(.system(size: m.chipFont, weight: .semibold))
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                        .frame(maxWidth: .infinity)
                        .frame(height: m.chip)
                        .background(Capsule().fill(index == chosen ? EditorLook.lit : Color.white.opacity(0.07)))
                        .contentShape(Capsule())
                }
                .buttonStyle(PressStyle())
                .accessibilityAddTraits(index == chosen ? .isSelected : [])
            }
        }
        .animation(.easeInOut(duration: 0.18), value: chosen)
    }
}

// Everything a control can press: the controller's inputs, the mouse's buttons and the keyboard's keys, those it
// presses lit. A button presses up to four at once.
private struct OutputList: View {
    @ObservedObject var model: TouchEditorModel
    let slot: TouchEditorModel.Slot
    let metrics: EditorMetrics

    var body: some View {
        let chosen = model.chosen, m = metrics
        VStack(alignment: .leading, spacing: m.size(14)) {
            if slot == .outputs {
                Text("Tap to add or take out; up to four press together.")
                    .font(.system(size: m.noteFont))
                    .foregroundStyle(EditorLook.note)
            }
            if slot == .click {
                OutputChip(title: "Nothing", lit: chosen.isEmpty, metrics: m) { model.clearClick() }
            }
            if !model.keysOnly {
                section("Controller", GamepadInput.allCases.map { TouchOutput.pad($0) }, chosen)
                section("Mouse", MouseButton.allCases.map { TouchOutput.mouse($0) }, chosen)
                section("MetalDeck", [.keyboard], chosen)
            }
            ForEach(guestKeyGroups.indices, id: \.self) { index in
                section(guestKeyGroups[index].title, guestKeyGroups[index].keys.map { TouchOutput.key($0.keysym) }, chosen)
            }
        }
    }

    private func section(_ title: String, _ outputs: [TouchOutput], _ chosen: [TouchOutput]) -> some View {
        let m = metrics
        return VStack(alignment: .leading, spacing: m.size(8)) {
            Text(title).font(.system(size: m.chipFont, weight: .semibold)).foregroundStyle(EditorLook.note)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: m.target(50)), spacing: m.size(6))], alignment: .leading,
                      spacing: m.size(6)) {
                ForEach(outputs, id: \.self) { output in
                    OutputChip(title: output.label, lit: chosen.contains(output), metrics: m) { model.choose(output) }
                        .accessibilityLabel(output.title)
                }
            }
        }
    }
}

private struct OutputChip: View {
    let title: String
    let lit: Bool
    let metrics: EditorMetrics
    let action: () -> Void

    var body: some View {
        let m = metrics
        Button(action: action) {
            Text(title)
                .font(.system(size: m.chipFont, weight: .semibold))
                .lineLimit(1)
                .minimumScaleFactor(0.6)
                .padding(.horizontal, m.size(8))
                .frame(minWidth: m.target(50), maxWidth: .infinity)
                .frame(height: m.chip)
                .background(RoundedRectangle(cornerRadius: m.size(10), style: .continuous)
                    .fill(lit ? EditorLook.lit : Color.white.opacity(0.07)))
                .contentShape(Rectangle())
                .animation(.easeInOut(duration: 0.15), value: lit)
        }
        .buttonStyle(PressStyle())
        .accessibilityAddTraits(lit ? .isSelected : [])
    }
}

// A number set freely: a finger dragged sideways along its pill turns it, a tap types it on the number pad, in the
// points of this screen. What is typed takes effect as it is typed, so Done keeps it; Cancel puts back the value from
// before.
private struct TouchValueRow: View {
    let value: TouchValue
    let current: Double
    let metrics: EditorMetrics
    let set: (Double) -> Void
    let typing: () -> Void
    @State private var editing = false
    @State private var text = ""
    @State private var before: Double?
    @State private var dragStart: Double?
    @FocusState private var focused: Bool
    @Environment(\.accessibilityReduceMotion) private var calm

    private var scale: Double { metrics.scale }

    var body: some View {
        let m = metrics
        VStack(spacing: 0) {
            HStack(spacing: m.size(8)) {
                Text(value.title).font(.system(size: m.textFont, weight: .semibold))
                Spacer(minLength: m.size(8))
                if editing {
                    field
                        .transition(.opacity)
                } else {
                    pill
                        .transition(.opacity)
                }
            }
            .frame(height: m.row)
            if value == .speed {
                // The sensitivity has a slider too, the user's ask; its number can still be typed or dragged.
                Slider(value: Binding(get: { sliderPosition(ofSensitivity: current) },
                                      set: { set(sensitivity(atSlider: $0)) }),
                       in: 0...1) { sliding in
                    if !sliding { Feedback.play(.move) }
                }
                .tint(EditorLook.lit)
                .accessibilityLabel(value.title)
                .accessibilityValue(value.text(current, scale: scale))
            }
        }
        .animation(calm ? .easeOut(duration: 0.12) : .spring(response: 0.28, dampingFraction: 0.85), value: editing)
        .onChange(of: focused) { focused in
            if !focused && editing { commit() }
        }
    }

    private var pill: some View {
        let m = metrics
        return HStack(spacing: m.size(7)) {
            Image(systemName: "arrow.left.and.right")
                .font(.system(size: m.size(10), weight: .bold))
                .foregroundStyle(EditorLook.note)
            Text(value.text(current, scale: scale))
                .font(.system(size: m.titleFont, weight: .semibold).monospacedDigit())
                .contentTransition(.numericText())
        }
        .padding(.horizontal, m.size(14))
        .frame(height: m.chip)
        .background(Capsule().fill(dragStart == nil ? EditorLook.well : EditorLook.lit.opacity(0.5)))
        .overlay(Capsule().strokeBorder(dragStart == nil ? Color.clear : EditorLook.ring, lineWidth: 1.5))
        .contentShape(Capsule())
        // Before the panel's scrolling, which would take a drag that strays from the horizontal.
        .highPriorityGesture(DragGesture(minimumDistance: 3)
            .onChanged { drag in
                let start = dragStart ?? current
                if dragStart == nil { dragStart = start }
                set(value.dragged(from: start, by: Double(drag.translation.width), scale: scale))
            }
            .onEnded { _ in
                dragStart = nil
                Feedback.play(.move)
            })
        .onTapGesture {
            text = "\(value.number(current, scale: scale))"
            before = current
            editing = true
            Feedback.play(.select)
            typing()
            DispatchQueue.main.async { focused = true }
        }
        .accessibilityLabel(value.title)
        .accessibilityValue(value.text(current, scale: scale))
        .accessibilityAdjustableAction { direction in
            set(value.dragged(from: current, by: direction == .increment ? 2 : -2, scale: scale))
        }
    }

    private var field: some View {
        let m = metrics
        return HStack(spacing: m.size(2)) {
            TextField("", text: $text)
                .keyboardType(.numberPad)
                .focused($focused)
                .multilineTextAlignment(.trailing)
                .font(.system(size: m.titleFont, weight: .semibold).monospacedDigit())
                .frame(width: m.size(54))
                .onChange(of: text) { typed in
                    let kept = value.fieldText(typed)
                    if kept != typed {
                        text = kept
                    } else if let number = value.parse(kept, scale: scale, keeping: before) {
                        set(number)
                    }
                }
            Text(value.unit)
                .font(.system(size: m.chipFont, weight: .semibold))
                .foregroundStyle(EditorLook.note)
                .padding(.leading, m.size(4))
            valueButton("checkmark", action: commit)
                .accessibilityLabel("Set")
            valueButton("xmark", action: cancel)
                .accessibilityLabel("Cancel")
        }
        .padding(.leading, m.size(12))
        .frame(height: m.chip)
        .background(Capsule().fill(EditorLook.well))
        .overlay(Capsule().strokeBorder(EditorLook.ring, lineWidth: 2))
    }

    // Set or Cancel beside the typed value: a small circle in a target of the row's height.
    private func valueButton(_ symbol: String, action: @escaping () -> Void) -> some View {
        let m = metrics
        return Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: m.noteFont, weight: .bold))
                .frame(width: m.smallDrawn, height: m.smallDrawn)
                .background(Circle().fill(Color.white.opacity(0.16)))
                .frame(width: m.chip, height: m.chip)
                .contentShape(Rectangle())
        }
        .buttonStyle(PressStyle())
    }

    // The number typed stays, held to its range; with nothing typed the value goes back to what it was.
    private func commit() {
        editing = false
        focused = false
        if let typed = value.parse(text, scale: scale, keeping: before) {
            set(typed)
            Feedback.play(.confirm)
        } else if let before {
            set(before)
        }
        before = nil
    }

    private func cancel() {
        if let before { set(before) }
        before = nil
        editing = false
        focused = false
    }
}
