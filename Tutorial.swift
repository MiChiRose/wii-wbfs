import SwiftUI

enum TutorialTarget: Hashable {
    case mode(BatchMode)
    case source
}

enum TutorialStep: Int, CaseIterable {
    case prepare, source, transfer, tiles, doctor

    var target: TutorialTarget {
        switch self {
        case .prepare: .mode(.prepare)
        case .source: .source
        case .transfer: .mode(.transfer)
        case .tiles: .mode(.tilesOnly)
        case .doctor: .mode(.doctor)
        }
    }

    var title: String {
        switch self {
        case .prepare: "Подготовить игры"
        case .source: "Выбрать папку"
        case .transfer: "На накопитель"
        case .tiles: "Только плитки"
        case .doctor: "Игровой доктор"
        }
    }

    var instruction: String {
        switch self {
        case .prepare: "Начни здесь, если игры ещё лежат в ISO или вперемешку. Приложение соберёт из них отдельную папку для Wii."
        case .source: "Нажми «Выбрать…» и укажи папку с играми. Затем выбери, куда сохранить результат, и нажми «Преобразовать»."
        case .transfer: "Этот пункт появляется, когда подключена SD-карта или USB-накопитель. Выбери готовую папку с играми и накопитель. Если места мало, выбери игры, которые хочешь взять с собой."
        case .tiles: "Этот режим создаёт ярлыки для главного меню Wii. Готовые ярлыки можно установить на консоли через YAWM."
        case .doctor: "Выбери папку или отдельный образ. Приложение проверит файлы и покажет, если найдёт повреждение."
        }
    }

    var previous: Self? { Self(rawValue: rawValue - 1) }
    var next: Self? { Self(rawValue: rawValue + 1) }
}

@MainActor
final class TutorialController: ObservableObject {
    @Published private(set) var step: TutorialStep?
    private let preferences: UserDefaults
    private let key = "didShowFirstRunTutorial"

    init(preferences: UserDefaults = .standard) {
        self.preferences = preferences
    }

    func showOnFirstLaunch() {
        if step == nil && !preferences.bool(forKey: key) { start() }
    }

    func start() {
        preferences.set(true, forKey: key)
        step = .prepare
    }

    func advance() { step = step?.next }
    func goBack() { if let previous = step?.previous { step = previous } }
    func finish() { step = nil }
}

struct TutorialAnchors: PreferenceKey {
    static let defaultValue: [TutorialTarget: Anchor<CGRect>] = [:]

    static func reduce(value: inout [TutorialTarget: Anchor<CGRect>], nextValue: () -> [TutorialTarget: Anchor<CGRect>]) {
        value.merge(nextValue(), uniquingKeysWith: { _, latest in latest })
    }
}

extension View {
    func tutorialTarget(_ target: TutorialTarget) -> some View {
        anchorPreference(key: TutorialAnchors.self, value: .bounds) { [target: $0] }
    }
}

struct TutorialOverlay: View {
    let step: TutorialStep
    let anchors: [TutorialTarget: Anchor<CGRect>]
    let palette: Palette
    let onNext: () -> Void
    let onBack: () -> Void
    let onFinish: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var cursor = SwiftUI.State<CGPoint?>(wrappedValue: nil)
    private var shownStep = SwiftUI.State<TutorialStep?>(wrappedValue: nil)
    @AccessibilityFocusState private var titleFocused: Bool

    var body: some View {
        GeometryReader { proxy in
            let hole = anchors[step.target].map { proxy[$0].insetBy(dx: -4, dy: -4) }
            let target = hole.map { CGPoint(x: $0.midX + 4, y: $0.midY + 6) }
            let width = min(338, proxy.size.width - 48)

            ZStack(alignment: .topLeading) {
                Rectangle().fill(.clear).contentShape(Rectangle()).onTapGesture {}
                    .accessibilityHidden(true)
                Path { path in
                    path.addRect(CGRect(origin: .zero, size: proxy.size))
                    if let hole { path.addRoundedRect(in: hole, cornerSize: CGSize(width: 9, height: 9)) }
                }
                .fill(.black.opacity(0.63), style: FillStyle(eoFill: true))
                .allowsHitTesting(false)
                .accessibilityHidden(true)
                if let hole {
                    RoundedRectangle(cornerRadius: 9)
                        .strokeBorder(.white.opacity(0.92), lineWidth: 1.5)
                        .shadow(color: palette.accent.opacity(0.65), radius: 8)
                        .frame(width: hole.width, height: hole.height)
                        .position(x: hole.midX, y: hole.midY)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
                if let point = cursor.wrappedValue ?? target {
                    TutorialCursor()
                        .fill(.white)
                        .overlay(TutorialCursor().stroke(.black, lineWidth: 1.2))
                        .shadow(color: .black.opacity(0.55), radius: 4, x: 0, y: 2)
                        .frame(width: 23, height: 31)
                        .position(x: point.x + 8, y: point.y + 13)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
                if reduceMotion || shownStep.wrappedValue == step {
                    bubble
                        .frame(width: width)
                        .position(bubblePosition(hole: hole, size: proxy.size, width: width))
                        .transition(reduceMotion ? .identity : .opacity)
                }
                VStack {
                    Spacer()
                    HStack {
                        Spacer()
                        Button(action: onFinish) {
                            Label("Закончить обучение", systemImage: "xmark")
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(palette.ink)
                                .padding(.horizontal, 14)
                                .frame(minHeight: 35)
                                .background { RaisedSurface(palette: palette, radius: 9) }
                                .contentShape(RoundedRectangle(cornerRadius: 9))
                        }
                        .buttonStyle(.plain)
                        .keyboardShortcut(.cancelAction)
                        Spacer()
                    }
                }
                .padding(23)
            }
            .task(id: target) {
                guard let target else { return }
                if reduceMotion {
                    cursor.wrappedValue = target
                } else {
                    if cursor.wrappedValue == nil {
                        cursor.wrappedValue = CGPoint(x: max(35, target.x - 145), y: max(48, target.y - 65))
                        try? await Task.sleep(for: .milliseconds(45))
                    }
                    guard !Task.isCancelled else { return }
                    withAnimation(.easeInOut(duration: 0.38)) { cursor.wrappedValue = target }
                }
            }
            .task(id: step) {
                if !reduceMotion {
                    try? await Task.sleep(for: .milliseconds(370))
                    guard !Task.isCancelled else { return }
                }
                withAnimation(reduceMotion ? nil : .easeOut(duration: 0.17)) { shownStep.wrappedValue = step }
                titleFocused = true
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Обучение работе с Wii WBFS")
    }

    private var bubble: some View {
        VStack(alignment: .leading, spacing: 9) {
            Text("Шаг \(step.rawValue + 1) из \(TutorialStep.allCases.count)")
                .font(.system(size: 11, weight: .medium, design: .monospaced))
                .foregroundStyle(palette.muted)
            Text(step.title)
                .font(.system(size: 19, weight: .semibold))
                .accessibilityAddTraits(.isHeader)
                .accessibilityFocused($titleFocused)
            Text(step.instruction)
                .font(.system(size: 13))
                .foregroundStyle(palette.muted)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                if step.previous != nil { Button("Назад", action: onBack) }
                Spacer()
                Button(step.next == nil ? "Готово" : "Далее", action: onNext)
                    .buttonStyle(GlassButtonStyle(palette: palette))
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(16)
        .foregroundStyle(palette.ink)
        .background { RaisedSurface(palette: palette, radius: 14) }
    }

    private func bubblePosition(hole: CGRect?, size: CGSize, width: CGFloat) -> CGPoint {
        guard let hole else { return CGPoint(x: size.width / 2, y: size.height / 2) }
        let x = max(width / 2 + 19, min(size.width - width / 2 - 19, hole.midX + 44))
        let below = hole.maxY + 106
        let y = below + 82 < size.height - 45 ? below : max(115, hole.minY - 107)
        return CGPoint(x: x, y: y)
    }
}

private struct TutorialCursor: Shape {
    func path(in rect: CGRect) -> Path {
        let vertices: [(CGFloat, CGFloat)] = [(0.10,0.04),(0.91,0.60),(0.56,0.62),(0.72,0.91),
                                              (0.53,0.98),(0.39,0.69),(0.13,0.88)]
        return Path { path in
            path.addLines(vertices.map { CGPoint(x: rect.width * $0.0, y: rect.height * $0.1) })
            path.closeSubpath()
        }
    }
}
