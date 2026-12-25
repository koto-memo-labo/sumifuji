import AppKit
import IMECore
import InputMethodKit

/// アクティブアプリのフォーカスを奪わない最小候補ウィンドウ。
/// カーソル座標の取得失敗や異常値（Chrome / ターミナル等）でも画面内の安全な位置へ表示する。
final class CandidateWindow {
    static let shared = CandidateWindow()

    private enum Layout {
        static let pageSize = 9
        static let minWidth: CGFloat = 180
        static let maxWidth: CGFloat = 360
        static let rowHeight: CGFloat = 24
        static let footerHeight: CGFloat = 18
        static let verticalPadding: CGFloat = 6
        static let horizontalPadding: CGFloat = 8
        static let caretGap: CGFloat = 4
        static let screenMargin: CGFloat = 8
        static let cornerRadius: CGFloat = 8
    }

    private final class NonActivatingPanel: NSPanel {
        override var canBecomeKey: Bool { false }
        override var canBecomeMain: Bool { false }
    }

    private let panel: NonActivatingPanel
    private let effectView: NSVisualEffectView
    private let stackView: NSStackView
    private var activeSpaceObserver: NSObjectProtocol?

    private init() {
        let initialFrame = NSRect(x: 0, y: 0, width: Layout.minWidth, height: Layout.rowHeight)
        let panel = NonActivatingPanel(
            contentRect: initialFrame,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.level = .popUpMenu
        panel.isFloatingPanel = true
        panel.hidesOnDeactivate = false
        panel.becomesKeyOnlyIfNeeded = true
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.ignoresMouseEvents = true
        panel.animationBehavior = .none
        panel.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary, .ignoresCycle, .transient]

        let effectView = NSVisualEffectView(frame: initialFrame)
        effectView.material = .popover
        effectView.blendingMode = .behindWindow
        effectView.state = .active
        effectView.wantsLayer = true
        effectView.layer?.cornerRadius = Layout.cornerRadius
        effectView.layer?.masksToBounds = true
        effectView.layer?.borderWidth = 0.5
        effectView.layer?.borderColor = NSColor.separatorColor.cgColor

        let stackView = NSStackView()
        stackView.orientation = .vertical
        stackView.alignment = .leading
        stackView.spacing = 2
        stackView.edgeInsets = NSEdgeInsets(
            top: Layout.verticalPadding,
            left: Layout.horizontalPadding,
            bottom: Layout.verticalPadding,
            right: Layout.horizontalPadding
        )
        stackView.translatesAutoresizingMaskIntoConstraints = false

        effectView.addSubview(stackView)
        NSLayoutConstraint.activate([
            stackView.topAnchor.constraint(equalTo: effectView.topAnchor),
            stackView.leadingAnchor.constraint(equalTo: effectView.leadingAnchor),
            stackView.trailingAnchor.constraint(equalTo: effectView.trailingAnchor),
            stackView.bottomAnchor.constraint(equalTo: effectView.bottomAnchor),
        ])

        panel.contentView = effectView

        self.panel = panel
        self.effectView = effectView
        self.stackView = stackView

        self.activeSpaceObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.activeSpaceDidChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.hide()
        }
    }

    deinit {
        if let activeSpaceObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(activeSpaceObserver)
        }
    }

    /// 候補リストと選択インデックスを描画し、注目文節先頭（`anchorUTF16Offset`）→ 未確定先頭（`0`）
    /// → マウスカーソル近傍 → メインスクリーン下部中央の 4 段フォールバックで画面内へ表示する。
    func show(
        candidates: [ConversionCandidate],
        selectedIndex: Int,
        client: (any IMKTextInput)?,
        anchorUTF16Offset: Int = 0
    ) {
        guard !candidates.isEmpty else {
            hide()
            return
        }

        let clampedIndex = min(max(0, selectedIndex), candidates.count - 1)
        let pageSize = Layout.pageSize
        let pageStart = (clampedIndex / pageSize) * pageSize
        let pageEnd = min(pageStart + pageSize, candidates.count)
        let visibleCandidates = Array(candidates[pageStart..<pageEnd])

        let panelSize = rebuildRows(
            visibleCandidates: visibleCandidates,
            selectedOffsetInPage: clampedIndex - pageStart,
            selectedIndex: clampedIndex,
            totalCount: candidates.count
        )

        let caretRect = fetchCaretRect(from: client, anchorUTF16Offset: anchorUTF16Offset)
        let origin = resolvePanelOrigin(caretRect: caretRect, panelSize: panelSize)
        panel.setFrame(NSRect(origin: origin, size: panelSize), display: true)
        panel.orderFrontRegardless()
    }

    /// 候補ウィンドウを非表示にする。
    func hide() {
        if panel.isVisible {
            panel.orderOut(nil)
        }
    }

    // MARK: - 描画構築

    private func rebuildRows(
        visibleCandidates: [ConversionCandidate],
        selectedOffsetInPage: Int,
        selectedIndex: Int,
        totalCount: Int
    ) -> NSSize {
        for arranged in stackView.arrangedSubviews {
            stackView.removeArrangedSubview(arranged)
            arranged.removeFromSuperview()
        }

        let textFont = NSFont.systemFont(ofSize: 14)
        let indexFont = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        var widestRow: CGFloat = Layout.minWidth - (Layout.horizontalPadding * 2)

        for (offset, candidate) in visibleCandidates.enumerated() {
            let isSelected = (offset == selectedOffsetInPage)
            let rowWidth = measureRowWidth(text: candidate.text, font: textFont)
            widestRow = max(widestRow, rowWidth)

            let rowView = makeRowView(
                displayNumber: offset + 1,
                text: candidate.text,
                isSelected: isSelected,
                textFont: textFont,
                indexFont: indexFont
            )
            stackView.addArrangedSubview(rowView)
        }

        let showFooter = totalCount > Layout.pageSize
        if showFooter {
            let footerLabel = NSTextField(labelWithString: "\(selectedIndex + 1) / \(totalCount)")
            footerLabel.font = NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .regular)
            footerLabel.textColor = .secondaryLabelColor
            footerLabel.alignment = .right
            footerLabel.translatesAutoresizingMaskIntoConstraints = false
            stackView.addArrangedSubview(footerLabel)
        }

        let contentWidth = min(max(widestRow, Layout.minWidth - Layout.horizontalPadding * 2), Layout.maxWidth - Layout.horizontalPadding * 2)
        for arranged in stackView.arrangedSubviews {
            arranged.widthAnchor.constraint(equalToConstant: contentWidth).isActive = true
        }

        let panelWidth = contentWidth + (Layout.horizontalPadding * 2)
        let rowCount = CGFloat(visibleCandidates.count)
        let rowSpacingTotal = max(0, rowCount - 1) * stackView.spacing
        let footerExtra = showFooter ? (Layout.footerHeight + stackView.spacing) : 0
        let panelHeight = (Layout.verticalPadding * 2) + (rowCount * Layout.rowHeight) + rowSpacingTotal + footerExtra

        effectView.frame = NSRect(x: 0, y: 0, width: panelWidth, height: panelHeight)
        return NSSize(width: panelWidth, height: panelHeight)
    }

    private func makeRowView(
        displayNumber: Int,
        text: String,
        isSelected: Bool,
        textFont: NSFont,
        indexFont: NSFont
    ) -> NSView {
        let container = NSView()
        container.wantsLayer = true
        container.translatesAutoresizingMaskIntoConstraints = false
        container.layer?.cornerRadius = 5
        container.layer?.backgroundColor = isSelected
            ? NSColor.selectedContentBackgroundColor.cgColor
            : NSColor.clear.cgColor

        let numberLabel = NSTextField(labelWithString: "\(displayNumber).")
        numberLabel.font = indexFont
        numberLabel.textColor = isSelected ? .alternateSelectedControlTextColor : .secondaryLabelColor
        numberLabel.alignment = .right
        numberLabel.translatesAutoresizingMaskIntoConstraints = false

        let textLabel = NSTextField(labelWithString: text)
        textLabel.font = textFont
        textLabel.textColor = isSelected ? .alternateSelectedControlTextColor : .labelColor
        textLabel.lineBreakMode = .byTruncatingTail
        textLabel.maximumNumberOfLines = 1
        textLabel.translatesAutoresizingMaskIntoConstraints = false

        container.addSubview(numberLabel)
        container.addSubview(textLabel)

        NSLayoutConstraint.activate([
            container.heightAnchor.constraint(equalToConstant: Layout.rowHeight),
            numberLabel.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 6),
            numberLabel.centerYAnchor.constraint(equalTo: container.centerYAnchor),
            numberLabel.widthAnchor.constraint(equalToConstant: 18),
            textLabel.leadingAnchor.constraint(equalTo: numberLabel.trailingAnchor, constant: 6),
            textLabel.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -6),
            textLabel.centerYAnchor.constraint(equalTo: container.centerYAnchor),
        ])

        return container
    }

    private func measureRowWidth(text: String, font: NSFont) -> CGFloat {
        let textSize = (text as NSString).size(withAttributes: [.font: font])
        // 番号欄 + 左右パディング分の余裕を加算
        return ceil(textSize.width) + 46
    }

    // MARK: - 座標取得と画面内フォールバック

    private func fetchCaretRect(
        from client: (any IMKTextInput)?,
        anchorUTF16Offset: Int
    ) -> NSRect? {
        guard let client else {
            return nil
        }

        // フォールバック 1: 注目文節先頭（anchorUTF16Offset）
        let safeOffset = max(0, anchorUTF16Offset)
        var primaryRect = NSRect.zero
        _ = client.attributes(forCharacterIndex: safeOffset, lineHeightRectangle: &primaryRect)
        if isValidCaretRect(primaryRect) {
            return primaryRect
        }

        guard safeOffset > 0 else {
            return nil
        }

        // フォールバック 2: 未確定文字列先頭（index = 0）
        var fallbackRect = NSRect.zero
        _ = client.attributes(forCharacterIndex: 0, lineHeightRectangle: &fallbackRect)
        if isValidCaretRect(fallbackRect) {
            return fallbackRect
        }

        return nil
    }

    private func isValidCaretRect(_ rect: NSRect) -> Bool {
        guard rect.origin.x.isFinite,
              rect.origin.y.isFinite,
              rect.size.width.isFinite,
              rect.size.height.isFinite else {
            return false
        }
        guard rect.size.width >= 0, rect.size.height >= 0 else {
            return false
        }
        // Chrome / Electron / ターミナル等で失敗時に返りやすい (0, 0, 0, 0) や原点付近の極小矩形を除外する。
        if rect == .zero {
            return false
        }
        if abs(rect.origin.x) < 1 && abs(rect.origin.y) < 1 && rect.size.height < 1 {
            return false
        }

        // 画面外矩形を除外し、resolvePanelOrigin 側のスクリーン解決と判定条件を一致させる。
        return screenContaining(rect: rect) != nil
    }

    private func resolvePanelOrigin(caretRect: NSRect?, panelSize: NSSize) -> NSPoint {
        if let caretRect, let screen = screenContaining(rect: caretRect) {
            let visible = screen.visibleFrame.insetBy(dx: Layout.screenMargin, dy: Layout.screenMargin)
            let belowY = caretRect.minY - panelSize.height - Layout.caretGap
            let aboveY = caretRect.maxY + Layout.caretGap
            let preferredY = belowY >= visible.minY ? belowY : aboveY
            return clamp(
                origin: NSPoint(x: caretRect.minX, y: preferredY),
                panelSize: panelSize,
                within: visible
            )
        }

        // フォールバック 1: マウスカーソル近傍（該当スクリーン内へクランプ）
        let mouseLocation = NSEvent.mouseLocation
        if let mouseScreen = screenContaining(point: mouseLocation) {
            let visible = mouseScreen.visibleFrame.insetBy(dx: Layout.screenMargin, dy: Layout.screenMargin)
            let preferredOrigin = NSPoint(
                x: mouseLocation.x + 12,
                y: mouseLocation.y - panelSize.height - 12
            )
            return clamp(origin: preferredOrigin, panelSize: panelSize, within: visible)
        }

        // フォールバック 2: メインスクリーン下部中央
        if let fallbackScreen = NSScreen.main ?? NSScreen.screens.first {
            let visible = fallbackScreen.visibleFrame.insetBy(dx: Layout.screenMargin, dy: Layout.screenMargin)
            let centeredOrigin = NSPoint(
                x: visible.midX - (panelSize.width / 2),
                y: visible.minY + 48
            )
            return clamp(origin: centeredOrigin, panelSize: panelSize, within: visible)
        }

        return NSPoint(x: 40, y: 40)
    }

    private func screenContaining(rect: NSRect) -> NSScreen? {
        let probePoint = NSPoint(x: rect.minX, y: rect.minY)
        if let direct = NSScreen.screens.first(where: { $0.frame.contains(probePoint) }) {
            return direct
        }
        return NSScreen.screens.first(where: { $0.frame.intersects(rect) })
    }

    private func screenContaining(point: NSPoint) -> NSScreen? {
        NSScreen.screens.first(where: { $0.frame.contains(point) })
    }

    private func clamp(origin: NSPoint, panelSize: NSSize, within visibleFrame: NSRect) -> NSPoint {
        let maxX = max(visibleFrame.minX, visibleFrame.maxX - panelSize.width)
        let maxY = max(visibleFrame.minY, visibleFrame.maxY - panelSize.height)
        let clampedX = min(max(origin.x, visibleFrame.minX), maxX)
        let clampedY = min(max(origin.y, visibleFrame.minY), maxY)
        return NSPoint(x: clampedX, y: clampedY)
    }
}
