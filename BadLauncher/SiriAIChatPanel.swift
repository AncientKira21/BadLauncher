import SwiftUI
import AppKit

// MARK: - Apple Intelligence / Siri Glow Visuals
// Animated multi-color glow design inspired by open-source SwiftUI projects:
// - Livsy90/IntelligenceGlow (https://github.com/Livsy90/IntelligenceGlow)
// - jacobamobin/AppleIntelligenceGlowEffect (https://github.com/jacobamobin/AppleIntelligenceGlowEffect)

enum SiriGlowPalette {
    static let colors: [Color] = [
        Color(red: 0.74, green: 0.51, blue: 0.95), // #BC82F3
        Color(red: 0.96, green: 0.73, blue: 0.92), // #F5B9EA
        Color(red: 0.55, green: 0.60, blue: 1.00), // #8D99FF
        Color(red: 1.00, green: 0.40, blue: 0.47), // #FF6778
        Color(red: 1.00, green: 0.73, blue: 0.44), // #FFBA71
        Color(red: 0.78, green: 0.53, blue: 1.00), // #C686FF
        Color(red: 0.74, green: 0.51, blue: 0.95)
    ]

    static let nsColors: [NSColor] = [
        NSColor(calibratedRed: 0.74, green: 0.51, blue: 0.95, alpha: 1.0),
        NSColor(calibratedRed: 0.55, green: 0.60, blue: 1.00, alpha: 1.0),
        NSColor(calibratedRed: 0.96, green: 0.73, blue: 0.92, alpha: 1.0),
        NSColor(calibratedRed: 1.00, green: 0.40, blue: 0.47, alpha: 1.0),
        NSColor(calibratedRed: 1.00, green: 0.73, blue: 0.44, alpha: 1.0)
    ]
}

/// Custom AppKit field editor that renders a glowing Apple Intelligence insertion cursor
/// inside SwiftUI TextFields when Siri AI (Beta) is enabled.
final class SiriGlowingFieldEditor: NSTextView {
    private var glowTimer: Timer?

    override init(frame frameRect: NSRect, textContainer container: NSTextContainer?) {
        super.init(frame: frameRect, textContainer: container)
        commonInit()
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        commonInit()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        commonInit()
    }

    private func commonInit() {
        isFieldEditor = true
    }

    override func becomeFirstResponder() -> Bool {
        let result = super.becomeFirstResponder()
        if result { startGlowAnimation() }
        return result
    }

    override func resignFirstResponder() -> Bool {
        stopGlowAnimation()
        return super.resignFirstResponder()
    }

    private func startGlowAnimation() {
        stopGlowAnimation()
        let timer = Timer(timeInterval: 1.0 / 24.0, repeats: true) { [weak self] _ in
            guard let self, self.window?.firstResponder === self else { return }
            self.setNeedsDisplay(self.visibleRect, avoidAdditionalLayout: true)
        }
        RunLoop.main.add(timer, forMode: .common)
        glowTimer = timer
    }

    private func stopGlowAnimation() {
        glowTimer?.invalidate()
        glowTimer = nil
    }

    private func currentAnimatedGlowColor() -> NSColor {
        let palette = SiriGlowPalette.nsColors
        let t = CACurrentMediaTime() * 0.7
        let scaled = t.truncatingRemainder(dividingBy: Double(palette.count))
        let index = Int(scaled) % palette.count
        let nextIndex = (index + 1) % palette.count
        let frac = CGFloat(scaled - floor(scaled))
        return palette[index].blended(withFraction: frac, of: palette[nextIndex]) ?? palette[0]
    }

    override func drawInsertionPoint(in rect: NSRect, color: NSColor, turnedOn flag: Bool) {
        guard flag else {
            super.drawInsertionPoint(in: rect, color: color, turnedOn: false)
            return
        }

        let glowColor = currentAnimatedGlowColor()
        NSGraphicsContext.saveGraphicsState()

        // Outer soft luminous halo around the caret
        let shadow = NSShadow()
        shadow.shadowColor = glowColor.withAlphaComponent(0.92)
        shadow.shadowBlurRadius = 9.0
        shadow.shadowOffset = .zero
        shadow.set()

        let caretWidth: CGFloat = max(2.2, rect.width)
        let caretRect = NSRect(
            x: rect.origin.x - (caretWidth - rect.width) * 0.5,
            y: rect.origin.y + 1,
            width: caretWidth,
            height: max(4, rect.height - 2)
        )
        let path = NSBezierPath(roundedRect: caretRect, xRadius: caretWidth * 0.5, yRadius: caretWidth * 0.5)
        glowColor.setFill()
        path.fill()

        // Crisp bright core
        let innerRect = caretRect.insetBy(dx: 0.45, dy: 0.5)
        let innerPath = NSBezierPath(roundedRect: innerRect, xRadius: innerRect.width * 0.5, yRadius: innerRect.width * 0.5)
        NSColor.white.withAlphaComponent(0.85).setFill()
        innerPath.fill()

        NSGraphicsContext.restoreGraphicsState()
    }
}

struct SiriGlowBorder: View {
    var cornerRadius: CGFloat = 20
    var lineWidth: CGFloat = 2.0
    var glowRadius: CGFloat = 10.0
    var intensity: Double = 0.85

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30.0)) { context in
            let angle = Angle.degrees(context.date.timeIntervalSinceReferenceDate * 55.0)
            let gradient = AngularGradient(
                gradient: Gradient(colors: SiriGlowPalette.colors),
                center: .center,
                angle: angle
            )

            ZStack {
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .stroke(gradient, lineWidth: lineWidth * 2.2)
                    .blur(radius: glowRadius)
                    .opacity(intensity * 0.55)

                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .stroke(gradient, lineWidth: lineWidth)
                    .opacity(intensity)
            }
        }
        .allowsHitTesting(false)
    }
}

struct SiriOrbIcon: View {
    var size: CGFloat = 18
    var isActive: Bool = false

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 24.0)) { context in
            let angle = Angle.degrees(context.date.timeIntervalSinceReferenceDate * (isActive ? 95.0 : 45.0))
            let gradient = AngularGradient(
                gradient: Gradient(colors: SiriGlowPalette.colors),
                center: .center,
                angle: angle
            )

            ZStack {
                Circle()
                    .fill(gradient)
                    .frame(width: size, height: size)
                    .blur(radius: isActive ? 5 : 2.5)
                    .opacity(isActive ? 0.75 : 0.45)

                Circle()
                    .stroke(gradient, lineWidth: 1.6)
                    .frame(width: size, height: size)

                Image(systemName: "sparkles")
                    .font(.system(size: size * 0.54, weight: .semibold))
                    .foregroundStyle(gradient)
            }
        }
    }
}

struct SiriAIChatPanel: View {
    @ObservedObject var siriAI: SiriAIManager
    let isFullscreen: Bool
    let onClose: () -> Void

    @State private var draftMessage: String = ""
    @FocusState private var isDraftFocused: Bool

    private let quickPrompts: [String] = [
        "Open Safari",
        "List my folders",
        "Switch to Light Mode",
        "How many apps do I have?"
    ]

    var body: some View {
        VStack(spacing: 0) {
            // Header
            HStack(spacing: 10) {
                SiriOrbIcon(size: 22, isActive: siriAI.isThinking)

                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 6) {
                        Text("Apple Intelligence")
                            .font(.system(size: 14, weight: .semibold))
                        Text("BETA")
                            .font(.system(size: 9.5, weight: .bold))
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1.5)
                            .background(Capsule().fill(Color.white.opacity(0.14)))
                    }
                    Text(siriAI.availabilityLabel)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }

                Spacer()

                if !siriAI.messages.isEmpty {
                    Button {
                        siriAI.clearConversation()
                    } label: {
                        Image(systemName: "trash")
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundStyle(.secondary)
                            .frame(width: 26, height: 26)
                            .background(Circle().fill(Color.primary.opacity(0.08)))
                    }
                    .buttonStyle(.plain)
                    .help("Clear conversation")
                }

                Button {
                    onClose()
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 26, height: 26)
                        .background(Circle().fill(Color.primary.opacity(0.08)))
                }
                .buttonStyle(.plain)
                .help("Close Apple Intelligence")
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)

            Divider().opacity(0.35)

            // Messages or quick prompts
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 10) {
                        if siriAI.messages.isEmpty {
                            VStack(alignment: .leading, spacing: 10) {
                                Text("Ask Apple Intelligence to open apps, organize folders, hide apps, or adjust Launchpad.")
                                    .font(.system(size: 13))
                                    .foregroundStyle(.secondary)

                                LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 8)], alignment: .leading, spacing: 8) {
                                    ForEach(quickPrompts, id: \.self) { prompt in
                                        Button {
                                            siriAI.send(prompt)
                                        } label: {
                                            HStack(spacing: 6) {
                                                Image(systemName: "sparkles")
                                                    .font(.system(size: 11))
                                                    .foregroundStyle(.purple.opacity(0.85))
                                                Text(prompt)
                                                    .font(.system(size: 12, weight: .medium))
                                                    .lineLimit(1)
                                            }
                                            .padding(.horizontal, 10)
                                            .padding(.vertical, 7)
                                            .frame(maxWidth: .infinity, alignment: .leading)
                                            .background(
                                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                                    .fill(Color.primary.opacity(0.07))
                                            )
                                        }
                                        .buttonStyle(.plain)
                                    }
                                }
                            }
                            .padding(.top, 6)
                        } else {
                            ForEach(siriAI.messages) { msg in
                                messageRow(msg)
                                    .id(msg.id)
                            }
                        }
                    }
                    .padding(14)
                }
                .onChange(of: siriAI.messages.count) { _, _ in
                    if let last = siriAI.messages.last {
                        withAnimation(.easeOut(duration: 0.18)) {
                            proxy.scrollTo(last.id, anchor: .bottom)
                        }
                    }
                }
                .onChange(of: siriAI.messages.last?.text) { _, _ in
                    if let last = siriAI.messages.last {
                        proxy.scrollTo(last.id, anchor: .bottom)
                    }
                }
            }

            Divider().opacity(0.35)

            // Follow-up composer
            HStack(spacing: 8) {
                TextField("Ask Apple Intelligence...", text: $draftMessage)
                    .textFieldStyle(.plain)
                    .font(.system(size: 13.5))
                    .focused($isDraftFocused)
                    .onSubmit {
                        submitDraft()
                    }

                Button {
                    submitDraft()
                } label: {
                    Image(systemName: "arrow.up.circle.fill")
                        .font(.system(size: 20))
                        .foregroundStyle(
                            draftMessage.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                            ? Color.secondary.opacity(0.45)
                            : Color.accentColor
                        )
                }
                .buttonStyle(.plain)
                .disabled(draftMessage.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || siriAI.isThinking)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
        }
        .background(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .fill(.ultraThinMaterial)
        )
        .overlay(
            SiriGlowBorder(
                cornerRadius: 18,
                lineWidth: siriAI.isThinking ? 2.2 : 1.4,
                glowRadius: siriAI.isThinking ? 12 : 7,
                intensity: siriAI.isThinking ? 0.95 : 0.65
            )
        )
        .shadow(color: Color.black.opacity(0.28), radius: 22, y: 10)
        .frame(
            maxWidth: isFullscreen ? 540 : .infinity,
            maxHeight: isFullscreen ? 420 : .infinity
        )
        .padding(isFullscreen ? 24 : 14)
        .onAppear {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
                isDraftFocused = true
            }
        }
    }

    @ViewBuilder
    private func messageRow(_ msg: SiriAIMessage) -> some View {
        HStack {
            if msg.role == .user { Spacer(minLength: 40) }

            VStack(alignment: msg.role == .user ? .trailing : .leading, spacing: 5) {
                if msg.text.isEmpty && msg.role == .assistant && siriAI.isThinking {
                    HStack(spacing: 6) {
                        ProgressView()
                            .controlSize(.small)
                        Text("Thinking...")
                            .font(.system(size: 12.5))
                            .foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .fill(Color.primary.opacity(0.08))
                    )
                } else {
                    AIMarkdownMessageView(text: msg.text, isUser: msg.role == .user)
                        .textSelection(.enabled)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .background(
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .fill(msg.role == .user ? Color.accentColor.opacity(0.85) : Color.primary.opacity(0.08))
                        )
                        .foregroundStyle(msg.role == .user ? Color.white : Color.primary)
                        .tint(msg.role == .user ? Color.white.opacity(0.95) : Color.accentColor)
                }

                if let badge = msg.actionBadge {
                    HStack(spacing: 4) {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 10.5))
                        Text(badge)
                            .font(.system(size: 10.5, weight: .medium))
                    }
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(Capsule().fill(Color.primary.opacity(0.07)))
                }
            }

            if msg.role == .assistant { Spacer(minLength: 40) }
        }
    }

    private func submitDraft() {
        let trimmed = draftMessage.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        draftMessage = ""
        siriAI.send(trimmed)
    }
}

private struct AIMarkdownMessageView: View {
    let text: String
    let isUser: Bool

    private enum Segment: Identifiable {
        case text(id: Int, content: String)
        case codeBlock(id: Int, language: String, code: String)

        var id: Int {
            switch self {
            case .text(let id, _), .codeBlock(let id, _, _): return id
            }
        }
    }

    private var segments: [Segment] {
        var result: [Segment] = []
        let lines = text.components(separatedBy: "\n")
        var inCodeBlock = false
        var codeLang = ""
        var buffer: [String] = []
        var nextID = 0

        func flushText() {
            guard !buffer.isEmpty else { return }
            result.append(.text(id: nextID, content: buffer.joined(separator: "\n")))
            nextID += 1
            buffer.removeAll()
        }

        func flushCode() {
            result.append(.codeBlock(id: nextID, language: codeLang, code: buffer.joined(separator: "\n")))
            nextID += 1
            buffer.removeAll()
            codeLang = ""
        }

        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("```") {
                if inCodeBlock {
                    flushCode()
                    inCodeBlock = false
                } else {
                    flushText()
                    codeLang = String(trimmed.dropFirst(3)).trimmingCharacters(in: .whitespaces)
                    inCodeBlock = true
                }
            } else {
                buffer.append(line)
            }
        }

        if inCodeBlock {
            flushCode()
        } else {
            flushText()
        }

        return result
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(segments) { segment in
                switch segment {
                case .text(_, let content):
                    renderTextBlock(content)
                case .codeBlock(_, let language, let code):
                    VStack(alignment: .leading, spacing: 4) {
                        if !language.isEmpty {
                            Text(language)
                                .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                                .opacity(0.65)
                        }
                        ScrollView(.horizontal, showsIndicators: false) {
                            Text(code)
                                .font(.system(size: 12, design: .monospaced))
                                .fixedSize(horizontal: true, vertical: false)
                        }
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 7)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(isUser ? Color.black.opacity(0.22) : Color.primary.opacity(0.08))
                    )
                }
            }
        }
    }

    @ViewBuilder
    private func renderTextBlock(_ content: String) -> some View {
        let lines = content.components(separatedBy: "\n")
        VStack(alignment: .leading, spacing: 4) {
            ForEach(Array(lines.enumerated()), id: \.offset) { _, rawLine in
                let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
                if trimmed.isEmpty {
                    Spacer().frame(height: 2)
                } else if trimmed.hasPrefix("### ") {
                    inlineMarkdownText(String(trimmed.dropFirst(4)))
                        .font(.system(size: 13.5, weight: .semibold))
                } else if trimmed.hasPrefix("## ") {
                    inlineMarkdownText(String(trimmed.dropFirst(3)))
                        .font(.system(size: 14.5, weight: .semibold))
                } else if trimmed.hasPrefix("# ") {
                    inlineMarkdownText(String(trimmed.dropFirst(2)))
                        .font(.system(size: 15.5, weight: .bold))
                } else if trimmed.hasPrefix("- ") || trimmed.hasPrefix("* ") {
                    HStack(alignment: .top, spacing: 6) {
                        Text("•")
                            .font(.system(size: 13, weight: .bold))
                        inlineMarkdownText(String(trimmed.dropFirst(2)))
                            .font(.system(size: 13))
                    }
                    .padding(.leading, 4)
                } else {
                    inlineMarkdownText(rawLine)
                        .font(.system(size: 13))
                }
            }
        }
    }

    private func inlineMarkdownText(_ raw: String) -> Text {
        if let attributed = try? AttributedString(
            markdown: raw,
            options: AttributedString.MarkdownParsingOptions(
                interpretedSyntax: .inlineOnlyPreservingWhitespace
            )
        ) {
            return Text(attributed)
        }
        return Text(raw)
    }
}
