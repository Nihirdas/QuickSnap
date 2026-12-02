import AppKit

/// Crop & Combine: a growing side-by-side strip you build one crop at a time.
///
/// Flow (driven from `AppDelegate`):
///   1. The app crops a region and opens this editor with it as the left panel.
///   2. "Crop Again" asks the app to hide this window, grab another region, and
///      hand it back — it's appended to the right of the strip.
///   3. The usual annotation tools draw across the whole strip, so an arrow can
///      run from "before" into "after".
///   4. "Done" (or closing the window) flattens the strip + marks into one PNG,
///      saves it to the folder, and copies it to the clipboard.
///
/// The display scale is locked from the first panel and never changes, so every
/// panel keeps a fixed position and existing annotations never drift when a new
/// panel is added. The strip can grow wider than the screen; the canvas lives in
/// a scroll view so it stays reachable, and the window is resizable.
final class CombineEditorWindowController: NSWindowController, NSWindowDelegate {

    private let canvas = AnnotationCanvasView()
    private let scrollView = NSScrollView()
    private let saveFolder: URL
    private var onClose: (() -> Void)?

    /// Asks the app to hide this window, capture + crop another region, and call
    /// back with it (or `nil` if the user cancelled the crop).
    var onCropAnother: ((@escaping (CGImage?) -> Void) -> Void)?

    private var panels: [CGImage] = []
    private var displayScale: CGFloat = 1       // native px → on-screen points; locked at first panel
    private var panelHeightPx: CGFloat = 1      // the shared pixel height all panels compose to
    private var gapPx: CGFloat = 20
    private var saved = false

    private let toolbarH: CGFloat = 52
    private let fontSizes = ["14", "20", "28", "36", "48"]
    private var doneButton: NSButton?

    init(firstPanel: CGImage, saveFolder: URL, onClose: @escaping () -> Void) {
        self.saveFolder = saveFolder
        self.onClose = onClose

        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 800, height: 400),
                              styleMask: [.titled, .closable, .resizable],
                              backing: .buffered, defer: false)
        window.title = "QuickSnap — Crop & Combine"
        window.subtitle = "“Crop Again” adds a panel on the right · saves & copies when you’re done"
        window.isReleasedWhenClosed = false
        // Menu-bar app has no Dock icon, so a normal window would be lost the
        // moment focus leaves. Float it and let it ride across Spaces so it's
        // always where you left it while you set up the next shot.
        window.level = .floating
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        super.init(window: window)
        window.delegate = self

        // Lock the geometry from the first panel: it composes at its own native
        // height (so it stays 1:1), and the display scale fits it into a little
        // under half the screen width, leaving room for a second panel beside it.
        panelHeightPx = CGFloat(firstPanel.height)
        gapPx = max(16, panelHeightPx * 0.02)
        let visible = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let boxW = (visible.width - 80) * 0.46
        let boxH = visible.height - 160
        displayScale = min(boxW / CGFloat(firstPanel.width),
                           boxH / CGFloat(firstPanel.height), 1.0)

        buildChrome()
        add(panel: firstPanel)
        window.center()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    // MARK: - Chrome

    private func buildChrome() {
        guard let window else { return }
        let content = NSView(frame: NSRect(x: 0, y: 0, width: 800, height: 400))

        scrollView.frame = NSRect(x: 0, y: toolbarH, width: 800, height: 400 - toolbarH)
        scrollView.autoresizingMask = [.width, .height]
        scrollView.hasHorizontalScroller = true
        scrollView.hasVerticalScroller = true
        scrollView.borderType = .noBorder
        scrollView.drawsBackground = true
        scrollView.backgroundColor = .windowBackgroundColor
        scrollView.documentView = canvas
        content.addSubview(scrollView)

        content.addSubview(buildToolbar(width: 800))
        window.contentView = content
    }

    private func buildToolbar(width: CGFloat) -> NSView {
        let bar = NSView(frame: NSRect(x: 0, y: 0, width: width, height: toolbarH))
        bar.autoresizingMask = [.width]
        bar.wantsLayer = true
        bar.layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor

        let tools = NSSegmentedControl(labels: ["↗ Arrow", "▢ Box", "◯ Circle", "T Text"],
                                       trackingMode: .selectOne, target: self, action: #selector(toolChanged(_:)))
        tools.selectedSegment = 1               // Box — matches the canvas's default tool

        let colorWell = NSColorWell()
        colorWell.color = .systemRed
        colorWell.target = self
        colorWell.action = #selector(colorChanged(_:))
        colorWell.widthAnchor.constraint(equalToConstant: 44).isActive = true

        let sizeLabel = NSTextField(labelWithString: "Size")
        sizeLabel.textColor = .secondaryLabelColor
        let sizePop = NSPopUpButton(frame: .zero, pullsDown: false)
        sizePop.addItems(withTitles: fontSizes)
        sizePop.selectItem(withTitle: "20")
        sizePop.target = self
        sizePop.action = #selector(fontSizeChanged(_:))

        let undo = NSButton(title: "Undo", target: self, action: #selector(undoTapped))
        undo.keyEquivalent = "z"                 // ⌘Z, the standard undo shortcut
        undo.keyEquivalentModifierMask = .command

        // "Crop Again" grabs another region and appends it to the right. "Done"
        // flattens + saves; it's deliberately NOT the Enter-default so pressing
        // Enter finishes a text box instead of closing the window mid-note.
        let cropAgain = NSButton(title: "Crop Again", target: self, action: #selector(cropAgainTapped))
        let done = NSButton(title: "Done", target: self, action: #selector(doneTapped))
        done.bezelStyle = .rounded
        doneButton = done

        let stack = NSStackView()
        stack.orientation = .horizontal
        stack.spacing = 10
        stack.translatesAutoresizingMaskIntoConstraints = false
        for v in [tools, colorWell, sizeLabel, sizePop, undo] { stack.addView(v, in: .leading) }
        stack.addView(cropAgain, in: .trailing)
        stack.addView(done, in: .trailing)
        bar.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: bar.leadingAnchor, constant: 14),
            stack.trailingAnchor.constraint(equalTo: bar.trailingAnchor, constant: -14),
            stack.centerYAnchor.constraint(equalTo: bar.centerYAnchor)
        ])
        return bar
    }

    // MARK: - Panels

    /// Append a cropped region and recompose the strip. Existing annotations keep
    /// their place: the scale is locked and panels only ever grow to the right.
    private func add(panel: CGImage) {
        canvas.commitPendingText()
        panels.append(panel)
        saved = false

        guard let composed = StitchComposer.combine(panels,
                                                    panelHeightPx: panelHeightPx,
                                                    gapPx: gapPx) else { return }
        let size = NSSize(width: CGFloat(composed.width) * displayScale,
                          height: CGFloat(composed.height) * displayScale)
        canvas.frame = NSRect(origin: .zero, size: size)
        canvas.backgroundImage = NSImage(cgImage: composed,
                                         size: NSSize(width: composed.width, height: composed.height))
        canvas.needsDisplay = true
        fitWindow(to: size)
        doneButton?.title = panels.count >= 2 ? "Done" : "Save"
    }

    /// Grow the window to show the strip, capped at the screen so it never spills
    /// off; past the cap the scroll view takes over. Keeps the window centred.
    private func fitWindow(to canvasSize: NSSize) {
        guard let window else { return }
        let visible = window.screen?.visibleFrame ?? NSScreen.main?.visibleFrame
            ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let contentW = min(canvasSize.width, visible.width - 40)
        let contentH = min(canvasSize.height, visible.height - toolbarH - 60) + toolbarH
        let old = window.frame
        window.setContentSize(NSSize(width: contentW, height: contentH))
        // Keep the window centred on its previous centre, clamped on-screen.
        var frame = window.frame
        frame.origin.x = old.midX - frame.width / 2
        frame.origin.y = old.midY - frame.height / 2
        frame.origin.x = max(visible.minX + 10, min(frame.origin.x, visible.maxX - frame.width - 10))
        frame.origin.y = max(visible.minY + 10, min(frame.origin.y, visible.maxY - frame.height - 10))
        window.setFrame(frame, display: true)
    }

    // MARK: - Toolbar actions

    @objc private func toolChanged(_ sender: NSSegmentedControl) {
        canvas.currentTool = AnnotationTool(rawValue: sender.selectedSegment) ?? .box
    }

    @objc private func colorChanged(_ sender: NSColorWell) {
        canvas.currentColor = sender.color
    }

    @objc private func fontSizeChanged(_ sender: NSPopUpButton) {
        canvas.currentFontSize = CGFloat(Int(sender.titleOfSelectedItem ?? "20") ?? 20)
    }

    @objc private func undoTapped() { canvas.undo() }

    @objc private func cropAgainTapped() {
        canvas.commitPendingText()
        guard let onCropAnother else { return }
        onCropAnother { [weak self] cropped in
            guard let self, let cropped else { return }   // cancelled crop = keep what we have
            self.add(panel: cropped)
        }
    }

    @objc private func doneTapped() {
        writeAndCopy()
        window?.close()
    }

    /// Flatten the strip + marks into a PNG, write it to the save folder, and copy
    /// it to the clipboard.
    @discardableResult
    private func writeAndCopy() -> Bool {
        guard let png = canvas.flattenedPNG() else { return false }
        try? png.write(to: saveFolder.appendingPathComponent(fileName()))
        if let image = NSImage(data: png) {
            let pasteboard = NSPasteboard.general
            pasteboard.clearContents()
            pasteboard.writeObjects([image])
        }
        Feedback.nudge()
        saved = true
        return true
    }

    private func fileName() -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd 'at' HH.mm.ss"
        return "Screenshot \(formatter.string(from: Date())) (combined).png"
    }

    // Closing the window (X or Done) saves whatever's on the strip, unless Done
    // already did. "Crop Again" hides the window with orderOut rather than
    // closing it, so it never trips this.
    func windowWillClose(_ notification: Notification) {
        if !saved, !panels.isEmpty { writeAndCopy() }
        onClose?()
        onClose = nil
    }
}
