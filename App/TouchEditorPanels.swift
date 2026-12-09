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

// The bar, the panel of the control picked and the controls to add, over the canvas. Each reports where it is drawn,
// so a finger anywhere else reaches the canvas. The bar stands where no control is under it and steps aside while a
// control is picked: the control's panel then takes one side of the screen, away from it.
struct TouchEditorChrome: View {
    @ObservedObject var model: TouchEditorModel
    static let space = "touchEditor"
    private static let barHeight: CGFloat = 52
    private static let paletteHeight: CGFloat = 90
    @State private var barWidth: CGFloat = 330
    @Environment(\.accessibilityReduceMotion) private var calm

    var body: some View {
        GeometryReader { geometry in
            let insets = geometry.safeAreaInsets
            let center = barCenter(size: CGSize(width: barWidth, height: Self.barHeight), area: model.area,
                                   controls: model.layout.controls.map { $0.frame(in: model.area) })
            let below = center.y < geometry.size.height / 2
            ZStack(alignment: .topLeading) {
                if model.selected == nil {
                    TouchEditorBar(model: model)
                        .fixedSize()
                        .background(GeometryReader { bar in
                            Color.clear
                                .onAppear { barWidth = bar.size.width }
                                .onChange(of: bar.size.width) { barWidth = $0 }
                        })
                        .reportFrame("bar", to: model)
                        .position(center)
                        .transition(calm ? .opacity : .opacity.combined(with: .scale(scale: 0.96)))
                    if model.adding {
                        let shift = (Self.barHeight + Self.paletteHeight) / 2 + 10
                        AddPalette(model: model)
                            .fixedSize()
                            .reportFrame("palette", to: model)
                            .position(x: center.x, y: center.y + (below ? shift : -shift))
                            .transition(calm ? .opacity : .opacity.combined(with: .offset(y: below ? -12 : 12)))
                    }
                }
                if let control = model.control {
                    let leading = control.frame(in: model.area).midX > model.bounds.midX
                    HStack(spacing: 0) {
                        if !leading { Spacer(minLength: 0) }
                        ControlPanel(model: model, control: control)
                            .frame(width: 304)
                            .frame(maxHeight: geometry.size.height - max(insets.top, 12) - max(insets.bottom, 12))
                            .reportFrame(leading ? "panel-leading" : "panel-trailing", to: model)
                        if leading { Spacer(minLength: 0) }
                    }
                    .padding(.top, max(insets.top, 12))
                    .padding(.leading, max(insets.leading, 14))
                    .padding(.trailing, max(insets.trailing, 14))
                    .id(leading)
                    .transition(calm ? .opacity
                                : .opacity.combined(with: .offset(x: leading ? -40 : 40)))
                }
            }
            .frame(width: geometry.size.width, height: geometry.size.height, alignment: .topLeading)
            .animation(calm ? .easeOut(duration: 0.15) : .spring(response: 0.32, dampingFraction: 0.86),
                       value: model.selected == nil)
            .animation(calm ? .easeOut(duration: 0.15) : .spring(response: 0.32, dampingFraction: 0.86),
                       value: model.adding)
            .animation(calm ? .easeOut(duration: 0.15) : .spring(response: 0.4, dampingFraction: 0.86), value: center)
        }
        .ignoresSafeArea(.container)
        .coordinateSpace(name: Self.space)
        .foregroundStyle(.white)
    }
}

private struct FrameReport: ViewModifier {
    let key: String
    let model: TouchEditorModel

    func body(content: Content) -> some View {
        content.background(GeometryReader { geometry in
            let frame = geometry.frame(in: .named(TouchEditorChrome.space))
            Color.clear
                .onAppear { model.chromeFrames[key] = frame }
                .onChange(of: frame) { model.chromeFrames[key] = $0 }
                .onDisappear { model.chromeFrames[key] = nil }
        })
    }
}

private extension View {
    func reportFrame(_ key: String, to model: TouchEditorModel) -> some View {
        modifier(FrameReport(key: key, model: model))
    }
}

// Where the layout is kept, what can be done to it, and a question in the bar's place before Reset or Cancel acts.
private struct TouchEditorBar: View {
    @ObservedObject var model: TouchEditorModel
    @Environment(\.accessibilityReduceMotion) private var calm

    var body: some View {
        HStack(spacing: 6) {
            if let ask = model.ask {
                question(ask)
                    .transition(.opacity)
            } else {
                tools
                    .transition(.opacity)
            }
        }
        .padding(6)
        .frame(height: 52)
        .background(Capsule().fill(EditorLook.panel))
        .overlay(Capsule().strokeBorder(EditorLook.rim, lineWidth: 1))
        .animation(.easeInOut(duration: 0.18), value: model.ask)
    }

    // Over a game the layout is kept for the game alone or for every game of its family; from Settings, for the family.
    @ViewBuilder
    private var tools: some View {
        if model.overGame {
            Chips(titles: ["This game", "All games"], chosen: model.forGame ? 0 : 1) { index in
                model.forGame = index == 0
                Feedback.play(.move)
            }
            .accessibilityLabel("Keep for")
            .accessibilityValue(model.forGame ? model.gameName ?? "This game" : model.family.title)
        } else {
            Text(model.family.title)
                .font(.system(size: 15, weight: .semibold))
                .lineLimit(1)
                .padding(.horizontal, 12)
        }
        Divider().frame(height: 24).overlay(Color.white.opacity(0.12))
        EditorButton(symbol: "plus", title: nil, lit: model.adding) {
            model.adding.toggle()
            Feedback.play(.select)
        }
        .accessibilityLabel("Add a control")
        EditorButton(symbol: "arrow.counterclockwise", title: nil) {
            model.adding = false
            model.ask = .reset
            Feedback.play(.select)
        }
        .accessibilityLabel("Reset")
        Divider().frame(height: 24).overlay(Color.white.opacity(0.12))
        EditorButton(symbol: "xmark", title: nil) { model.cancel() }
            .accessibilityLabel("Cancel")
        EditorButton(symbol: "checkmark", title: "Done", lit: true) { model.done() }
    }

    @ViewBuilder
    private func question(_ ask: TouchEditorModel.Ask) -> some View {
        Text(ask == .reset ? "Go back to \(model.fallbackName)?" : "Leave without keeping your changes?")
            .font(.system(size: 14, weight: .semibold))
            .lineLimit(1)
            .minimumScaleFactor(0.7)
            .padding(.horizontal, 12)
        EditorButton(symbol: ask == .reset ? "arrow.counterclockwise" : "trash", title: ask == .reset ? "Reset" : "Discard",
                  lit: true) {
            if ask == .reset { model.reset() } else { model.cancel() }
        }
        EditorButton(symbol: "arrow.uturn.backward", title: "Keep") {
            model.ask = nil
            Feedback.play(.back)
        }
    }
}

private struct EditorButton: View {
    let symbol: String
    let title: String?
    var lit = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: symbol).font(.system(size: 14, weight: .bold))
                if let title { Text(title).font(.system(size: 14, weight: .semibold)) }
            }
            .padding(.horizontal, title == nil ? 0 : 14)
            .frame(minWidth: 40)
            .frame(height: 40)
            .background(Capsule().fill(lit ? EditorLook.lit : Color.white.opacity(0.07)))
        }
        .buttonStyle(PressStyle())
    }
}

// Choices side by side, the one taken lit; the light glides to the next one taken.
private struct Chips: View {
    let titles: [String]
    let chosen: Int
    let pick: (Int) -> Void
    @Namespace private var light
    @Environment(\.accessibilityReduceMotion) private var calm

    var body: some View {
        HStack(spacing: 2) {
            ForEach(titles.indices, id: \.self) { index in
                Button {
                    if index != chosen { pick(index) }
                } label: {
                    Text(titles[index])
                        .font(.system(size: 13, weight: .semibold))
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                        .padding(.horizontal, 12)
                        .frame(height: 34)
                        .background {
                            if index == chosen {
                                Capsule().fill(EditorLook.lit).matchedGeometryEffect(id: "light", in: light)
                            }
                        }
                        .foregroundStyle(index == chosen ? .white : Color.white.opacity(0.72))
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(index == chosen ? .isSelected : [])
            }
        }
        .padding(3)
        .background(Capsule().fill(Color.white.opacity(0.07)))
        .animation(calm ? .easeOut(duration: 0.15) : .spring(response: 0.3, dampingFraction: 0.82), value: chosen)
    }
}

// A control to add, put in the middle and picked at once.
private struct AddPalette: View {
    @ObservedObject var model: TouchEditorModel

    var body: some View {
        HStack(spacing: 8) {
            ForEach(TouchControlKind.allCases, id: \.self) { kind in
                Button { model.add(kind) } label: {
                    VStack(spacing: 6) {
                        Image(systemName: symbol(kind)).font(.system(size: 22, weight: .semibold))
                        Text(kind.title).font(.system(size: 12, weight: .semibold))
                    }
                    .frame(width: 82, height: 70)
                    .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.white.opacity(0.07)))
                }
                .buttonStyle(PressStyle())
            }
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 22, style: .continuous).fill(EditorLook.panel))
        .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous).strokeBorder(EditorLook.rim, lineWidth: 1))
    }

    private func symbol(_ kind: TouchControlKind) -> String {
        switch kind {
        case .button: return "a.circle.fill"
        case .trigger: return "lt.rectangle.roundedtop.fill"
        case .stick: return "l.joystick.fill"
        case .dpad: return "dpad.fill"
        }
    }
}

// The control picked: what it does and its values, or the list of what it can press.
private struct ControlPanel: View {
    @ObservedObject var model: TouchEditorModel
    let control: TouchControl
    @Environment(\.accessibilityReduceMotion) private var calm

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            ScrollViewReader { proxy in
                ScrollView(.vertical, showsIndicators: false) {
                    ZStack {
                        if let slot = model.slot {
                            OutputList(model: model, slot: slot)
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
                    .padding(.horizontal, 14)
                    .padding(.bottom, 14)
                }
            }
        }
        .background(RoundedRectangle(cornerRadius: 22, style: .continuous).fill(EditorLook.panel))
        .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous).strokeBorder(EditorLook.rim, lineWidth: 1))
        .animation(calm ? .easeOut(duration: 0.15) : .spring(response: 0.3, dampingFraction: 0.86), value: model.slot)
    }

    private var header: some View {
        HStack(spacing: 10) {
            if model.slot != nil {
                RoundButton(symbol: "chevron.left") {
                    model.slot = nil
                    Feedback.play(.back)
                }
                .accessibilityLabel("Back")
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(model.slot.map(slotTitle) ?? control.kind.title)
                    .font(.system(size: 17, weight: .bold))
                Text(subtitle)
                    .font(.system(size: 12))
                    .foregroundStyle(EditorLook.note)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
            if model.slot == nil {
                RoundButton(symbol: "trash", tint: Color(hex: 0xff6f6f)) { model.removeSelected() }
                    .accessibilityLabel("Remove")
            }
            RoundButton(symbol: "xmark") {
                model.selected = nil
                Feedback.play(.back)
            }
            .accessibilityLabel("Close")
        }
        .padding(14)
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
        VStack(alignment: .leading, spacing: 14) {
            switch control.kind {
            case .button, .trigger:
                LinkRow(title: "Presses", value: outputsLabel(control.outputs)) { open(.outputs) }
            case .stick:
                Labeled("Moves") {
                    WrapChips(titles: StickTarget.allCases.map(\.title),
                              chosen: StickTarget.allCases.firstIndex(of: control.target) ?? 0) {
                        model.setTarget(StickTarget.allCases[$0])
                        Feedback.play(.move)
                    }
                }
                if control.target == .keys {
                    ForEach(0..<4, id: \.self) { index in
                        LinkRow(title: ["Up", "Down", "Left", "Right"][index],
                                value: control.keys.indices.contains(index) ? guestKey(control.keys[index])?.label ?? "?" : "?") {
                            open(.key(index))
                        }
                    }
                }
                Labeled("Stays") {
                    Chips(titles: ["Fixed", "Floating"], chosen: control.floating ? 1 : 0) {
                        model.setFloating($0 == 1)
                        Feedback.play(.move)
                    }
                }
                LinkRow(title: "Double tap", value: control.outputs.isEmpty ? "Nothing" : outputsLabel(control.outputs)) {
                    open(.click)
                }
            case .dpad:
                let mapping = ArmsMapping(control.arms)
                Labeled("Arms press") {
                    WrapChips(titles: ArmsMapping.allCases.map(\.title),
                              chosen: ArmsMapping.allCases.firstIndex(of: mapping) ?? 0) { index in
                        let chosen = ArmsMapping.allCases[index]
                        if chosen == .own { open(.arm(0)) } else { model.setArms(chosen) }
                        Feedback.play(.move)
                    }
                }
                if mapping == .own {
                    ForEach(0..<4, id: \.self) { index in
                        LinkRow(title: ["Up", "Down", "Left", "Right"][index],
                                value: control.arms.indices.contains(index) ? outputsLabel(control.arms[index]) : "?") {
                            open(.arm(index))
                        }
                    }
                }
            }
            ForEach(touchValues(for: control), id: \.self) { value in
                TouchValueRow(value: value, current: value.value(of: control), set: { model.set(value, $0) },
                              typing: { typing(value) })
                    .id(value)
            }
            Text(note)
                .font(.system(size: 12))
                .foregroundStyle(EditorLook.note)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var note: String {
        switch control.kind {
        case .button: return "Drag it to move it; the round handle or a pinch resizes it. A finger sliding onto another button presses that one."
        case .trigger: return "With travel, the trigger pulls further as the finger goes down it; at 0 a touch pulls it all the way."
        case .stick: return control.floating ? "A floating stick starts where the finger lands in its area." : "Double tap the stick and hold to press its click."
        case .dpad: return "Between two arms, the d-pad presses both."
        }
    }

    private func open(_ slot: TouchEditorModel.Slot) {
        model.slot = slot
        Feedback.play(.select)
    }
}

private struct RoundButton: View {
    let symbol: String
    var tint = Color.white
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 14, weight: .bold))
                .foregroundStyle(tint)
                .frame(width: 34, height: 34)
                .background(Circle().fill(Color.white.opacity(0.08)))
        }
        .buttonStyle(PressStyle())
    }
}

private struct Labeled<Content: View>: View {
    let title: String
    let content: Content

    init(_ title: String, @ViewBuilder content: () -> Content) {
        self.title = title
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.system(size: 14, weight: .semibold))
            content
        }
    }
}

// A row that opens a list: its title, and what it is set to.
private struct LinkRow: View {
    let title: String
    let value: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Text(title).font(.system(size: 14, weight: .semibold))
                Spacer(minLength: 8)
                Text(value)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(Color.white.opacity(0.8))
                    .lineLimit(1)
                Image(systemName: "chevron.right")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(EditorLook.note)
            }
            .padding(.horizontal, 12)
            .frame(height: 42)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(EditorLook.well))
            .contentShape(Rectangle())
        }
        .buttonStyle(PressStyle())
    }
}

// Choices that wrap onto more lines, for a panel too narrow to hold them in one.
private struct WrapChips: View {
    let titles: [String]
    let chosen: Int
    let pick: (Int) -> Void

    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 84), spacing: 6)], alignment: .leading, spacing: 6) {
            ForEach(titles.indices, id: \.self) { index in
                Button {
                    if index != chosen { pick(index) }
                } label: {
                    Text(titles[index])
                        .font(.system(size: 13, weight: .semibold))
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                        .frame(maxWidth: .infinity)
                        .frame(height: 34)
                        .background(Capsule().fill(index == chosen ? EditorLook.lit : Color.white.opacity(0.07)))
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

    var body: some View {
        let chosen = model.chosen
        VStack(alignment: .leading, spacing: 14) {
            if slot == .outputs {
                Text("Tap to add or take out; up to four press together.")
                    .font(.system(size: 12))
                    .foregroundStyle(EditorLook.note)
            }
            if slot == .click {
                OutputChip(title: "Nothing", lit: chosen.isEmpty) { model.clearClick() }
            }
            if !model.keysOnly {
                section("Controller", GamepadInput.allCases.map { TouchOutput.pad($0) }, chosen)
                section("Mouse", MouseButton.allCases.map { TouchOutput.mouse($0) }, chosen)
            }
            ForEach(guestKeyGroups.indices, id: \.self) { index in
                section(guestKeyGroups[index].title, guestKeyGroups[index].keys.map { TouchOutput.key($0.keysym) }, chosen)
            }
        }
    }

    private func section(_ title: String, _ outputs: [TouchOutput], _ chosen: [TouchOutput]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.system(size: 13, weight: .semibold)).foregroundStyle(EditorLook.note)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 50), spacing: 6)], alignment: .leading, spacing: 6) {
                ForEach(outputs, id: \.self) { output in
                    OutputChip(title: output.label, lit: chosen.contains(output)) { model.choose(output) }
                        .accessibilityLabel(output.title)
                }
            }
        }
    }
}

private struct OutputChip: View {
    let title: String
    let lit: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 13, weight: .semibold))
                .lineLimit(1)
                .minimumScaleFactor(0.6)
                .padding(.horizontal, 8)
                .frame(minWidth: 50, maxWidth: .infinity)
                .frame(height: 36)
                .background(RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(lit ? EditorLook.lit : Color.white.opacity(0.07)))
                .animation(.easeInOut(duration: 0.15), value: lit)
        }
        .buttonStyle(PressStyle())
        .accessibilityAddTraits(lit ? .isSelected : [])
    }
}

// A number set freely: a finger dragged sideways along its pill turns it, a tap types it on the number pad. What is
// typed takes effect as it is typed, so Done keeps it; Cancel puts back the value from before.
private struct TouchValueRow: View {
    let value: TouchValue
    let current: Double
    let set: (Double) -> Void
    let typing: () -> Void
    @State private var editing = false
    @State private var text = ""
    @State private var before: Double?
    @State private var dragStart: Double?
    @FocusState private var focused: Bool
    @Environment(\.accessibilityReduceMotion) private var calm

    var body: some View {
        HStack(spacing: 8) {
            Text(value.title).font(.system(size: 14, weight: .semibold))
            Spacer(minLength: 8)
            if editing {
                field
                    .transition(.opacity)
            } else {
                pill
                    .transition(.opacity)
            }
        }
        .frame(height: 42)
        .animation(calm ? .easeOut(duration: 0.12) : .spring(response: 0.28, dampingFraction: 0.85), value: editing)
        .onChange(of: focused) { focused in
            if !focused && editing { commit() }
        }
    }

    private var pill: some View {
        HStack(spacing: 7) {
            Image(systemName: "arrow.left.and.right")
                .font(.system(size: 10, weight: .bold))
                .foregroundStyle(EditorLook.note)
            Text(value.text(current))
                .font(.system(size: 15, weight: .semibold).monospacedDigit())
                .contentTransition(.numericText())
        }
        .padding(.horizontal, 14)
        .frame(height: 36)
        .background(Capsule().fill(dragStart == nil ? EditorLook.well : EditorLook.lit.opacity(0.5)))
        .overlay(Capsule().strokeBorder(dragStart == nil ? Color.clear : EditorLook.ring, lineWidth: 1.5))
        .contentShape(Capsule())
        // Before the panel's scrolling, which would take a drag that strays from the horizontal.
        .highPriorityGesture(DragGesture(minimumDistance: 3)
            .onChanged { drag in
                let start = dragStart ?? current
                if dragStart == nil { dragStart = start }
                set(value.dragged(from: start, by: Double(drag.translation.width)))
            }
            .onEnded { _ in
                dragStart = nil
                Feedback.play(.move)
            })
        .onTapGesture {
            text = "\(value.number(current))"
            before = current
            editing = true
            Feedback.play(.select)
            typing()
            DispatchQueue.main.async { focused = true }
        }
        .accessibilityLabel(value.title)
        .accessibilityValue(value.text(current))
        .accessibilityAdjustableAction { direction in
            set(value.dragged(from: current, by: direction == .increment ? 2 : -2))
        }
    }

    private var field: some View {
        HStack(spacing: 6) {
            TextField("", text: $text)
                .keyboardType(.numberPad)
                .focused($focused)
                .multilineTextAlignment(.trailing)
                .font(.system(size: 15, weight: .semibold).monospacedDigit())
                .frame(width: 54)
                .onChange(of: text) { typed in
                    let kept = value.fieldText(typed)
                    if kept != typed {
                        text = kept
                    } else if let number = value.parse(kept) {
                        set(number)
                    }
                }
            Text(value.unit)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(EditorLook.note)
            Button(action: commit) {
                Image(systemName: "checkmark").font(.system(size: 12, weight: .bold)).frame(width: 28, height: 28)
                    .background(Circle().fill(Color.white.opacity(0.16)))
            }
            .buttonStyle(PressStyle())
            .accessibilityLabel("Set")
            Button(action: cancel) {
                Image(systemName: "xmark").font(.system(size: 12, weight: .bold)).frame(width: 28, height: 28)
                    .background(Circle().fill(Color.white.opacity(0.16)))
            }
            .buttonStyle(PressStyle())
            .accessibilityLabel("Cancel")
        }
        .padding(.leading, 12)
        .padding(.trailing, 4)
        .frame(height: 36)
        .background(Capsule().fill(EditorLook.well))
        .overlay(Capsule().strokeBorder(EditorLook.ring, lineWidth: 2))
    }

    // The number typed stays, held to its range; with nothing typed the value goes back to what it was.
    private func commit() {
        editing = false
        focused = false
        if let typed = value.parse(text) {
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
