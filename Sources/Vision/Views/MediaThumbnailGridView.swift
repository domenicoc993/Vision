import AppKit
import CoreMedia

/// Reusable inline rename text field overlay shared by Media Pool table rows and grid cards.
@MainActor
public final class InlineRenameSession: NSObject, NSTextFieldDelegate {
    private static var activeSession: InlineRenameSession?
    private weak var textField: NSTextField?
    private weak var maskedView: NSView?
    private var outsideClickMonitor: Any?
    private let initialText: String
    private let onCommit: (String) -> Void
    private var finished = false
    private var isArmed = false

    public static func begin(
        in hostView: NSView,
        frame: NSRect,
        font: NSFont,
        initialText: String,
        maskedView: NSView? = nil,
        onCommit: @escaping (String) -> Void
    ) {
        activeSession?.cancel()

        let tf = NSTextField(frame: frame)
        tf.stringValue = initialText
        tf.font = font
        tf.textColor = .white
        tf.backgroundColor = NSColor(calibratedWhite: 0.10, alpha: 1.0)
        tf.drawsBackground = true
        tf.isEditable = true
        tf.isSelectable = true
        tf.isEnabled = true
        tf.isBordered = false
        tf.isBezeled = false
        tf.focusRingType = .none
        tf.wantsLayer = true
        tf.layer?.cornerRadius = 4
        tf.layer?.borderWidth = 1.5
        tf.layer?.borderColor = NSColor.systemCyan.cgColor
        tf.lineBreakMode = .byTruncatingTail
        tf.usesSingleLineMode = true

        let session = InlineRenameSession(
            textField: tf,
            maskedView: maskedView,
            initialText: initialText,
            onCommit: onCommit
        )
        activeSession = session
        tf.delegate = session
        maskedView?.isHidden = true
        hostView.addSubview(tf, positioned: .above, relativeTo: nil)

        // Defer firstResponder & text selection until after context-menu dismissal finishes unwinding
        DispatchQueue.main.async { [weak session, weak hostView, weak tf] in
            guard let session = session, !session.finished,
                  let hostView = hostView, let tf = tf,
                  let window = hostView.window else {
                session?.cancel()
                return
            }
            window.makeKeyAndOrderFront(nil)
            window.makeFirstResponder(tf)
            tf.selectText(nil)
            if let editor = tf.currentEditor() as? NSTextView {
                editor.selectedRange = NSRange(location: 0, length: (tf.stringValue as NSString).length)
            }
            session.isArmed = true
            session.outsideClickMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak session, weak tf] event in
                guard let session = session, session.isArmed, !session.finished, let tf = tf else { return event }
                if event.window !== tf.window {
                    session.commit()
                    return event
                }
                let pt = tf.convert(event.locationInWindow, from: nil)
                if !tf.bounds.contains(pt) {
                    session.commit()
                }
                return event
            }
        }
    }

    private init(
        textField: NSTextField,
        maskedView: NSView?,
        initialText: String,
        onCommit: @escaping (String) -> Void
    ) {
        self.textField = textField
        self.maskedView = maskedView
        self.initialText = initialText
        self.onCommit = onCommit
        super.init()
    }

    public func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        if commandSelector == #selector(NSResponder.insertNewline(_:)) ||
           commandSelector == #selector(NSResponder.insertNewlineIgnoringFieldEditor(_:)) {
            commit()
            return true
        }
        if commandSelector == #selector(NSResponder.cancelOperation(_:)) {
            cancel()
            return true
        }
        return false
    }

    public func controlTextDidEndEditing(_ obj: Notification) {
        guard isArmed else { return }
        commit()
    }

    private func commit() {
        guard !finished else { return }
        finished = true
        let trimmed = textField?.stringValue.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        cleanup()
        if !trimmed.isEmpty && trimmed != initialText {
            onCommit(trimmed)
        }
    }

    public func cancel() {
        guard !finished else { return }
        finished = true
        cleanup()
    }

    private func cleanup() {
        if let monitor = outsideClickMonitor {
            NSEvent.removeMonitor(monitor)
            outsideClickMonitor = nil
        }
        if InlineRenameSession.activeSession === self {
            InlineRenameSession.activeSession = nil
        }
        maskedView?.isHidden = false
        textField?.delegate = nil
        textField?.removeFromSuperview()
    }
}

public enum GridCardItem: Equatable {
    case timeline(TimelineModel, index: Int)
    case folder(MediaFolder)
    case media(MediaItem)
    case musicTrack(MusicLibraryTrack)

    public static func == (lhs: GridCardItem, rhs: GridCardItem) -> Bool {
        switch (lhs, rhs) {
        case (.timeline(let t1, _), .timeline(let t2, _)):
            return t1.id == t2.id
        case (.folder(let f1), .folder(let f2)):
            return f1.id == f2.id
        case (.media(let m1), .media(let m2)):
            return m1.id == m2.id
        case (.musicTrack(let tr1), .musicTrack(let tr2)):
            return tr1.id == tr2.id
        default:
            return false
        }
    }

    public var id: UUID {
        switch self {
        case .timeline(let t, _): return t.id
        case .folder(let f): return f.id
        case .media(let m): return m.id
        case .musicTrack(let tr): return tr.stableUUID
        }
    }
}

public final class MediaThumbnailCardView: NSView, NSDraggingSource {
    public let gridItem: GridCardItem
    public var sequenceNumber: Int = 1 {
        didSet {
            seqBadgeLabel.stringValue = "#\(sequenceNumber)"
        }
    }
    public var isSelected: Bool = false {
        didSet {
            if !isSelected {
                cancelPendingRename()
            }
            updateBorder()
        }
    }

    public var onDoubleClicked: (() -> Void)?
    public var onSelected: ((NSEvent.ModifierFlags) -> Void)?
    public var onSlowClickRenameRequested: (() -> Void)?
    public var canTriggerSlowClickRename: (() -> Bool)?
    public var onOrientationChanged: ((ClipOrientation) -> Void)?
    public var onMoveToFolder: ((UUID?) -> Void)?
    public var getAllSelectedItems: (() -> [MediaItem])?
    public var getAllSelectedMusicTracks: (() -> [MusicLibraryTrack])?
    public var onInsertToTimeline: (() -> Void)?
    public var onDeleteFromPool: (() -> Void)?
    public var getSelectedDeletableCount: (() -> Int)?
    public var onDeleteSelectedFromPool: (() -> Void)?
    public var onInsertMusicTrack: ((MusicLibraryTrack) -> Void)?
    public var onAddMusicTracksToFolder: (([URL], UUID?) -> Void)?
    public var onOpenTimeline: ((TimelineModel, Int) -> Void)?
    public var onRenameTimeline: ((Int) -> Void)?
    public var onDuplicateTimeline: ((Int) -> Void)?
    public var onTimelineSettings: ((TimelineModel, Int) -> Void)?
    public var onConvertToSelection: ((Int) -> Void)?
    public var onConvertToTimeline: ((Int) -> Void)?
    public var onExportTimelineVideo: ((TimelineModel, Int) -> Void)?
    public var onExportTimeline: ((TimelineModel, Int) -> Void)?
    public var onDeleteTimeline: ((Int) -> Void)?
    public var onOpenFolder: ((MediaFolder) -> Void)?
    public var onRenameFolder: ((MediaFolder) -> Void)?
    public var onRelinkFolder: ((MediaFolder) -> Void)?
    public var onSmartCullFolder: ((MediaFolder) -> Void)?
    public var onDeleteFolder: ((MediaFolder) -> Void)?
    public var onSmartCullTimeline: ((TimelineModel) -> Void)?
    public var onCompareSelectionAI: ((TimelineModel) -> Void)?
    public var onSmartCullMedia: (([MediaItem]) -> Void)?
    public var onRenameMedia: ((MediaItem) -> Void)?
    public var onRelinkMedia: (([MediaItem]) -> Void)?
    public var onReplaceMediaSource: ((MediaItem) -> Void)?
    public var onDropItemsIntoFolder: (([UUID], UUID) -> Void)?
    public var onDropFoldersIntoFolder: (([UUID], UUID) -> Void)?
    public var onDropURLsIntoFolder: (([URL], UUID) -> Void)?

    private let imageView = NSImageView()
    private let titleLabel = NSTextField(labelWithString: "")
    private let durBadgeLabel = NSTextField(labelWithString: "")
    private let seqBadgeLabel = NSTextField(labelWithString: "#1")
    private let proxyBadgeBg = NSView()
    private let proxyBadgeLabel = NSTextField(labelWithString: "⚡ PROXY")
    private var isFolderDropTarget: Bool = false
    private var mouseDownLocation: NSPoint = .zero
    private var didMouseDownOnAlreadySelected: Bool = false
    private var didMouseDownOnTitleBand: Bool = false
    private var pendingRenameWorkItem: DispatchWorkItem?

    public init(gridItem: GridCardItem, sequenceNumber: Int = 1) {
        self.gridItem = gridItem
        self.sequenceNumber = sequenceNumber
        super.init(frame: .zero)
        setupUI()
    }

    required init?(coder: NSCoder) { fatalError() }

    private func setupUI() {
        wantsLayer = true
        layer?.backgroundColor = NSColor(calibratedWhite: 0.125, alpha: 1.0).cgColor
        layer?.cornerRadius = 6
        updateBorder()

        if case .folder = gridItem {
            registerForDraggedTypes([kMediaItemPasteboardType, kFolderPasteboardType, .fileURL, .URL, NSPasteboard.PasteboardType("NSFilenamesPboardType")])
        }

        // Thumbnail / Icon Image
        imageView.translatesAutoresizingMaskIntoConstraints = false
        imageView.imageScaling = .scaleProportionallyUpOrDown
        imageView.wantsLayer = true
        imageView.layer?.backgroundColor = NSColor(calibratedWhite: 0.06, alpha: 1.0).cgColor
        imageView.layer?.cornerRadius = 4
        imageView.layer?.masksToBounds = true
        addSubview(imageView)

        // Sequence Number Badge (#1, #2...) top-left
        let seqBadgeBg = NSView()
        seqBadgeBg.translatesAutoresizingMaskIntoConstraints = false
        seqBadgeBg.wantsLayer = true
        seqBadgeBg.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.85).cgColor
        seqBadgeBg.layer?.cornerRadius = 3
        addSubview(seqBadgeBg)

        seqBadgeLabel.translatesAutoresizingMaskIntoConstraints = false
        seqBadgeLabel.stringValue = "#\(sequenceNumber)"
        seqBadgeLabel.font = NSFont.monospacedDigitSystemFont(ofSize: 9, weight: .bold)
        seqBadgeLabel.textColor = .systemYellow
        seqBadgeLabel.lineBreakMode = .byTruncatingTail
        seqBadgeBg.addSubview(seqBadgeLabel)

        // Duration / Subtitle Badge top-right
        let durBadgeBg = NSView()
        durBadgeBg.translatesAutoresizingMaskIntoConstraints = false
        durBadgeBg.wantsLayer = true
        durBadgeBg.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.85).cgColor
        durBadgeBg.layer?.cornerRadius = 3
        addSubview(durBadgeBg)

        durBadgeLabel.translatesAutoresizingMaskIntoConstraints = false
        durBadgeLabel.font = NSFont.monospacedDigitSystemFont(ofSize: 9, weight: .bold)
        durBadgeLabel.textColor = .white
        durBadgeBg.addSubview(durBadgeLabel)

        // Proxy Badge bottom-left of image
        proxyBadgeBg.translatesAutoresizingMaskIntoConstraints = false
        proxyBadgeBg.wantsLayer = true
        proxyBadgeBg.layer?.backgroundColor = NSColor.systemTeal.withAlphaComponent(0.85).cgColor
        proxyBadgeBg.layer?.cornerRadius = 3
        proxyBadgeBg.isHidden = true
        addSubview(proxyBadgeBg)

        proxyBadgeLabel.translatesAutoresizingMaskIntoConstraints = false
        proxyBadgeLabel.font = NSFont.monospacedDigitSystemFont(ofSize: 8, weight: .heavy)
        proxyBadgeLabel.textColor = .black
        proxyBadgeBg.addSubview(proxyBadgeLabel)

        // Title Label
        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.font = NSFont.systemFont(ofSize: 10, weight: .medium)
        titleLabel.lineBreakMode = .byTruncatingTail
        addSubview(titleLabel)

        NSLayoutConstraint.activate([
            imageView.topAnchor.constraint(equalTo: topAnchor, constant: 4),
            imageView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 4),
            imageView.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -4),
            imageView.bottomAnchor.constraint(equalTo: titleLabel.topAnchor, constant: -4),

            seqBadgeBg.leadingAnchor.constraint(equalTo: imageView.leadingAnchor, constant: 4),
            seqBadgeBg.topAnchor.constraint(equalTo: imageView.topAnchor, constant: 4),
            seqBadgeBg.trailingAnchor.constraint(lessThanOrEqualTo: durBadgeBg.leadingAnchor, constant: -4),
            seqBadgeBg.heightAnchor.constraint(equalToConstant: 16),

            seqBadgeLabel.leadingAnchor.constraint(equalTo: seqBadgeBg.leadingAnchor, constant: 4),
            seqBadgeLabel.trailingAnchor.constraint(equalTo: seqBadgeBg.trailingAnchor, constant: -4),
            seqBadgeLabel.centerYAnchor.constraint(equalTo: seqBadgeBg.centerYAnchor),

            durBadgeBg.trailingAnchor.constraint(equalTo: imageView.trailingAnchor, constant: -4),
            durBadgeBg.topAnchor.constraint(equalTo: imageView.topAnchor, constant: 4),
            durBadgeBg.heightAnchor.constraint(equalToConstant: 16),

            durBadgeLabel.leadingAnchor.constraint(equalTo: durBadgeBg.leadingAnchor, constant: 4),
            durBadgeLabel.trailingAnchor.constraint(equalTo: durBadgeBg.trailingAnchor, constant: -4),
            durBadgeLabel.centerYAnchor.constraint(equalTo: durBadgeBg.centerYAnchor),

            proxyBadgeBg.leadingAnchor.constraint(equalTo: imageView.leadingAnchor, constant: 4),
            proxyBadgeBg.bottomAnchor.constraint(equalTo: imageView.bottomAnchor, constant: -4),
            proxyBadgeBg.heightAnchor.constraint(equalToConstant: 14),

            proxyBadgeLabel.leadingAnchor.constraint(equalTo: proxyBadgeBg.leadingAnchor, constant: 3),
            proxyBadgeLabel.trailingAnchor.constraint(equalTo: proxyBadgeBg.trailingAnchor, constant: -3),
            proxyBadgeLabel.centerYAnchor.constraint(equalTo: proxyBadgeBg.centerYAnchor),

            titleLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 6),
            titleLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6),
            titleLabel.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -4),
            titleLabel.heightAnchor.constraint(equalToConstant: 16)
        ])

        configureContent()
    }

    private var isOfflineMediaCard: Bool {
        if case .media(let m) = gridItem {
            return !m.isMediaAvailableOnDisk
        }
        return false
    }

    private func updateBorder() {
        if isFolderDropTarget {
            layer?.borderColor = NSColor.systemOrange.cgColor
            layer?.borderWidth = 2.5
        } else if isSelected {
            layer?.borderColor = NSColor.systemCyan.cgColor
            layer?.borderWidth = 2.5
        } else if isOfflineMediaCard {
            layer?.borderColor = NSColor.systemRed.withAlphaComponent(0.9).cgColor
            layer?.borderWidth = 1.6
        } else {
            layer?.borderColor = NSColor(calibratedWhite: 0.3, alpha: 1.0).cgColor
            layer?.borderWidth = 1.0
        }
    }

    private func configureContent() {
        switch gridItem {
        case .timeline(let tl, _):
            if tl.isSelection {
                let clipCount = tl.videoTracks.first?.clips.count ?? 0
                imageView.image = Lucide.image(.sparkles, size: 38, color: .systemPurple)
                titleLabel.stringValue = tl.name
                titleLabel.textColor = .systemPurple
                durBadgeLabel.stringValue = "\(clipCount) clip"
                seqBadgeLabel.stringValue = "SEL"
            } else {
                imageView.image = Lucide.image(.clapperboard, size: 40, color: .systemCyan)
                titleLabel.stringValue = tl.name
                titleLabel.textColor = .systemCyan
                durBadgeLabel.stringValue = "\(Int(tl.format.size.width))×\(Int(tl.format.size.height))"
                seqBadgeLabel.stringValue = "TL"
            }
            proxyBadgeBg.isHidden = true

        case .folder(let f):
            imageView.image = Lucide.image(.folder, size: 40, color: .systemOrange)
            titleLabel.stringValue = f.name
            titleLabel.textColor = .systemOrange
            durBadgeLabel.stringValue = "\(f.itemIds.count) el."
            seqBadgeLabel.stringValue = "DIR"
            proxyBadgeBg.isHidden = true

        case .media(let m):
            let isAvailable = m.isMediaAvailableOnDisk
            layer?.backgroundColor = isAvailable
                ? NSColor(calibratedWhite: 0.125, alpha: 1.0).cgColor
                : NSColor(calibratedRed: 0.28, green: 0.06, blue: 0.07, alpha: 1.0).cgColor
            updateBorder()
            titleLabel.stringValue = isAvailable ? m.name : "[Offline] \(m.name)"
            titleLabel.textColor = isAvailable ? .labelColor : .systemRed
            durBadgeLabel.stringValue = isAvailable ? m.formattedDuration : "OFFLINE"
            durBadgeLabel.textColor = isAvailable ? .white : .systemRed
            seqBadgeLabel.stringValue = "#\(sequenceNumber)"
            proxyBadgeBg.isHidden = !m.hasProxy || !isAvailable
            if !isAvailable {
                self.toolTip = "File non trovato: \(m.url.path)\nTasto destro > Ricollega clip..."
            }

            if !isAvailable {
                imageView.layer?.backgroundColor = NSColor(calibratedRed: 0.16, green: 0.03, blue: 0.04, alpha: 1.0).cgColor
                imageView.image = Lucide.image(.alertTriangle, size: 34, color: .systemRed)
            } else if m.hasVideo {
                imageView.layer?.backgroundColor = NSColor(calibratedWhite: 0.06, alpha: 1.0).cgColor
                let cached = ThumbnailCache.shared.thumbnail(
                    for: m.effectiveURL,
                    durationSeconds: CMTimeGetSeconds(m.duration),
                    fallbackImage: m.thumbnail
                )
                if let thumb = cached {
                    imageView.image = thumb
                } else {
                    imageView.image = Lucide.image(.film, size: 32, color: .systemIndigo)
                }
            } else {
                imageView.layer?.backgroundColor = NSColor(calibratedWhite: 0.06, alpha: 1.0).cgColor
                imageView.image = Lucide.image(.music, size: 34, color: .systemGreen)
            }

        case .musicTrack(let tr):
            titleLabel.stringValue = tr.displayTitle
            titleLabel.textColor = .labelColor
            durBadgeLabel.stringValue = tr.formattedDuration
            if let art = tr.artist, !art.isEmpty {
                seqBadgeLabel.stringValue = art
            } else {
                seqBadgeLabel.stringValue = "♪"
            }
            proxyBadgeBg.isHidden = true
            var tipParts = [tr.displayTitle]
            if let art = tr.artist, !art.isEmpty { tipParts.append(art) }
            if let alb = tr.album, !alb.isEmpty { tipParts.append(alb) }
            if let gen = tr.genre, !gen.isEmpty { tipParts.append(gen) }
            tipParts.append(tr.name)
            self.toolTip = tipParts.joined(separator: "\n")

            if let cover = ThumbnailCache.shared.artworkThumbnail(for: tr.url) {
                imageView.image = cover
            } else {
                imageView.image = Lucide.image(.music, size: 34, color: .systemOrange)
            }
        }
    }

    public func refreshMediaThumbnail() {
        if case .media(let m) = gridItem, m.hasVideo {
            if let thumb = ThumbnailCache.shared.thumbnail(
                for: m.effectiveURL,
                durationSeconds: CMTimeGetSeconds(m.duration),
                fallbackImage: m.thumbnail
            ) {
                imageView.image = thumb
            }
        }
    }

    public func beginInlineTitleRename(initialText: String, onCommit: @escaping (String) -> Void) {
        layoutSubtreeIfNeeded()
        var rect = titleLabel.frame.insetBy(dx: -3, dy: -2)
        rect.size.height = max(rect.height, 20)
        rect = rect.intersection(bounds.insetBy(dx: 2, dy: 1))
        InlineRenameSession.begin(
            in: self,
            frame: rect,
            font: titleLabel.font ?? NSFont.systemFont(ofSize: 10, weight: .medium),
            initialText: initialText,
            maskedView: titleLabel,
            onCommit: onCommit
        )
    }

    public func refreshThumbnailIfMatches(urlPath: String) {
        switch gridItem {
        case .media(let m):
            guard m.hasVideo else { return }
            if m.effectiveURL.standardizedFileURL.path == urlPath || m.url.standardizedFileURL.path == urlPath {
                if let thumb = ThumbnailCache.shared.thumbnail(
                    for: m.effectiveURL,
                    durationSeconds: CMTimeGetSeconds(m.duration),
                    fallbackImage: m.thumbnail
                ) {
                    imageView.image = thumb
                }
            }
        case .musicTrack(let tr):
            if tr.url.standardizedFileURL.path == urlPath,
               let cover = ThumbnailCache.shared.artworkThumbnail(for: tr.url) {
                imageView.image = cover
            }
        default:
            break
        }
    }

    deinit {
        pendingRenameWorkItem?.cancel()
    }

    public func cancelPendingRename() {
        pendingRenameWorkItem?.cancel()
        pendingRenameWorkItem = nil
    }

    private var isRenameableItem: Bool {
        switch gridItem {
        case .timeline, .folder, .media:
            return true
        case .musicTrack:
            return false
        }
    }

    // Drag-out handling (NSDraggingSource)
    public override func mouseDown(with event: NSEvent) {
        cancelPendingRename()
        mouseDownLocation = event.locationInWindow
        if event.clickCount >= 2 {
            didMouseDownOnAlreadySelected = false
            didMouseDownOnTitleBand = false
            onDoubleClicked?()
            return
        }

        let isMultiMod = event.modifierFlags.contains(.shift) || event.modifierFlags.contains(.command)
        if isSelected && !isMultiMod {
            didMouseDownOnAlreadySelected = true
            let localPt = convert(event.locationInWindow, from: nil)
            didMouseDownOnTitleBand = isRenameableItem && (localPt.y <= titleLabel.frame.maxY + 4.0)
        } else {
            didMouseDownOnAlreadySelected = false
            didMouseDownOnTitleBand = false
            onSelected?(event.modifierFlags)
        }
    }

    public override func mouseUp(with event: NSEvent) {
        if didMouseDownOnAlreadySelected {
            let wasTitleClick = didMouseDownOnTitleBand
            didMouseDownOnAlreadySelected = false
            didMouseDownOnTitleBand = false
            let upPoint = event.locationInWindow
            let dist = hypot(upPoint.x - mouseDownLocation.x, upPoint.y - mouseDownLocation.y)
            if dist <= 4.0 {
                onSelected?(event.modifierFlags)
                if wasTitleClick, canTriggerSlowClickRename?() == true {
                    let delay = min(max(0.22, NSEvent.doubleClickInterval), 0.38)
                    let work = DispatchWorkItem { [weak self] in
                        guard let self = self, self.isSelected, self.window != nil else { return }
                        self.onSlowClickRenameRequested?()
                    }
                    pendingRenameWorkItem = work
                    DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
                }
            }
        }
    }

    public override func mouseDragged(with event: NSEvent) {
        cancelPendingRename()
        didMouseDownOnAlreadySelected = false
        didMouseDownOnTitleBand = false

        let dragPoint = event.locationInWindow
        let dist = hypot(dragPoint.x - mouseDownLocation.x, dragPoint.y - mouseDownLocation.y)
        guard dist > 4.0 else { return }

        if case .timeline(let tl, _) = gridItem, tl.isSelection {
            let pbItem = NSPasteboardItem()
            pbItem.setString(tl.id.uuidString, forType: kSelectionPasteboardType)
            let dragImage = Lucide.image(.sparkles, size: 32, color: .systemPurple)
            let dragItem = NSDraggingItem(pasteboardWriter: pbItem)
            dragItem.setDraggingFrame(NSRect(origin: frame.origin, size: NSSize(width: 48, height: 48)), contents: dragImage)
            beginDraggingSession(with: [dragItem], event: event, source: self)
            return
        }

        if case .musicTrack(let track) = gridItem {
            let tracksToDrag: [MusicLibraryTrack]
            if let allSelected = getAllSelectedMusicTracks?(), !allSelected.isEmpty, allSelected.contains(where: { $0.id == track.id }) {
                tracksToDrag = allSelected
            } else {
                tracksToDrag = [track]
            }

            var dragItems: [NSDraggingItem] = []
            let dragIcon = Lucide.image(.music, size: 34, color: .systemOrange)
            for (i, tr) in tracksToDrag.enumerated() {
                let pbItem = NSPasteboardItem()
                pbItem.setString(tr.url.absoluteString, forType: .fileURL)
                pbItem.setString(tr.url.path, forType: .string)
                let dragItem = NSDraggingItem(pasteboardWriter: pbItem)
                let offsetOrigin = NSPoint(x: frame.origin.x + CGFloat(i * 10), y: frame.origin.y + CGFloat(i * 10))
                dragItem.setDraggingFrame(NSRect(origin: offsetOrigin, size: NSSize(width: 56, height: 56)), contents: dragIcon)
                dragItems.append(dragItem)
            }
            beginDraggingSession(with: dragItems, event: event, source: self)
            return
        }

        if case .folder(let folder) = gridItem {
            let pbItem = NSPasteboardItem()
            pbItem.setString(folder.id.uuidString, forType: kFolderPasteboardType)
            let dragImage = Lucide.image(.folder, size: 36, color: .systemOrange)
            let dragItem = NSDraggingItem(pasteboardWriter: pbItem)
            dragItem.setDraggingFrame(NSRect(origin: frame.origin, size: NSSize(width: 48, height: 48)), contents: dragImage)
            beginDraggingSession(with: [dragItem], event: event, source: self)
            return
        }

        // Only media clips and selection timelines can be dragged out onto timeline or folders
        guard case .media(let item) = gridItem else { return }

        let itemsToDrag: [MediaItem]
        if let allSelected = getAllSelectedItems?(), !allSelected.isEmpty, allSelected.contains(where: { $0.id == item.id }) {
            itemsToDrag = allSelected
        } else {
            itemsToDrag = [item]
        }

        var dragItems: [NSDraggingItem] = []
        for (i, dItem) in itemsToDrag.enumerated() {
            let pbItem = NSPasteboardItem()
            pbItem.setString(dItem.id.uuidString, forType: kMediaItemPasteboardType)
            pbItem.setString(dItem.url.absoluteString, forType: .fileURL)
            pbItem.setString(dItem.url.path, forType: .string)

            let dragItem = NSDraggingItem(pasteboardWriter: pbItem)
            let dragImage: NSImage
            if dItem.hasVideo,
               let thumb = ThumbnailCache.shared.thumbnail(
                   for: dItem.effectiveURL,
                   durationSeconds: CMTimeGetSeconds(dItem.duration),
                   fallbackImage: dItem.thumbnail
               ) {
                dragImage = thumb
            } else if !dItem.hasVideo {
                dragImage = Lucide.image(.music, size: 42, color: .systemGreen)
            } else {
                let img = NSImage(size: NSSize(width: 80, height: 60))
                img.lockFocus()
                NSColor.darkGray.setFill()
                NSRect(x: 0, y: 0, width: 80, height: 60).fill()
                img.unlockFocus()
                dragImage = img
            }

            let offsetOrigin = NSPoint(x: frame.origin.x + CGFloat(i * 10), y: frame.origin.y + CGFloat(i * 10))
            dragItem.setDraggingFrame(NSRect(origin: offsetOrigin, size: NSSize(width: 80, height: 60)), contents: dragImage)
            dragItems.append(dragItem)
        }

        beginDraggingSession(with: dragItems, event: event, source: self)
    }

    public func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        [.copy, .move]
    }

    // Drag-in handling for Folder Cards (Dropping clips or folders into folder)
    public override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard case .folder(let targetFolder) = gridItem else { return [] }
        let pboard = sender.draggingPasteboard
        if let pbItems = pboard.pasteboardItems {
            var folderIds: [UUID] = []
            for pbItem in pbItems {
                if let str = pbItem.string(forType: kFolderPasteboardType), let uuid = UUID(uuidString: str) {
                    folderIds.append(uuid)
                }
            }
            if !folderIds.isEmpty {
                let valid = folderIds.contains { !EditorProject.shared.isDescendantFolder(targetFolder.id, of: $0) }
                if !valid { return [] }
                isFolderDropTarget = true
                updateBorder()
                return .move
            }
        }
        if pboard.types?.contains(kMediaItemPasteboardType) == true {
            isFolderDropTarget = true
            updateBorder()
            return .move
        }
        let urls = MediaPoolViewController.extractFileURLs(from: pboard)
        if !urls.isEmpty || pboard.types?.contains(.fileURL) == true {
            isFolderDropTarget = true
            updateBorder()
            return .copy
        }
        return []
    }

    public override func draggingExited(_ sender: NSDraggingInfo?) {
        guard case .folder = gridItem else { return }
        isFolderDropTarget = false
        updateBorder()
    }

    public override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        guard case .folder(let f) = gridItem else { return false }
        isFolderDropTarget = false
        updateBorder()

        var ids: [UUID] = []
        var folderIds: [UUID] = []
        let pboard = sender.draggingPasteboard
        if let pbItems = pboard.pasteboardItems {
            for pbItem in pbItems {
                if let str = pbItem.string(forType: kFolderPasteboardType), let uuid = UUID(uuidString: str) {
                    folderIds.append(uuid)
                }
                if let str = pbItem.string(forType: kMediaItemPasteboardType), let uuid = UUID(uuidString: str) {
                    ids.append(uuid)
                }
            }
        }
        if !folderIds.isEmpty {
            onDropFoldersIntoFolder?(folderIds, f.id)
            return true
        }
        if !ids.isEmpty {
            onDropItemsIntoFolder?(ids, f.id)
            return true
        }
        let urls = MediaPoolViewController.extractFileURLs(from: pboard)
        if !urls.isEmpty {
            onDropURLsIntoFolder?(urls, f.id)
            return true
        }
        return false
    }

    // Context Menu
    public override func rightMouseDown(with event: NSEvent) {
        cancelPendingRename()
        if !isSelected {
            onSelected?(event.modifierFlags)
        }

        var items: [VisionMenuItem] = []

        switch gridItem {
        case .timeline(let tl, let idx):
            let kindTitle = tl.isSelection ? "Selezione" : "Timeline"
            let multiCount = isSelected ? (getSelectedDeletableCount?() ?? 0) : 0
            items.append(.header(multiCount > 1 ? "\(multiCount) elementi selezionati" : tl.name))
            items.append(.action(title: "Apri \(kindTitle)", icon: tl.isSelection ? .sparkles : .play, iconColor: tl.isSelection ? .systemPurple : .systemCyan) { [weak self] in
                self?.onOpenTimeline?(tl, idx)
            })
            items.append(.action(title: "Impostazioni timeline...", icon: .settings2) { [weak self] in
                self?.onTimelineSettings?(tl, idx)
            })
            items.append(.action(title: "Rinomina...", icon: .pencil) { [weak self] in
                self?.onRenameTimeline?(idx)
            })
            items.append(.action(title: "Duplica", icon: .copy) { [weak self] in
                self?.onDuplicateTimeline?(idx)
            })
            items.append(.action(title: "Esporta Video (.mp4 / .mov / ProRes)...", icon: .film, iconColor: .systemGreen) { [weak self] in
                self?.onExportTimelineVideo?(tl, idx)
            })
            items.append(.action(title: "Esporta Final Cut XML (.fcpxmld)...", icon: .fileCode2, iconColor: .systemCyan) { [weak self] in
                self?.onExportTimeline?(tl, idx)
            })
            items.append(.separator)
            items.append(.action(
                title: tl.isSelection ? "Selezione AI da questa Selezione..." : "Selezione AI da questa Timeline...",
                icon: .wandSparkles,
                iconColor: .systemPurple
            ) { [weak self] in
                self?.onSmartCullTimeline?(tl)
            })
            if tl.isSelection {
                items.append(.action(
                    title: "Confronta AI vs Manuale...",
                    icon: .scale,
                    iconColor: .systemCyan
                ) { [weak self] in
                    self?.onCompareSelectionAI?(tl)
                })
            }
            items.append(.separator)
            if tl.isSelection {
                items.append(.action(title: "Converti in Timeline normale", icon: .arrowLeftRight, iconColor: .systemCyan) { [weak self] in
                    self?.onConvertToTimeline?(idx)
                })
            } else {
                let canConvert = tl.canConvertToSelection.allowed
                items.append(.action(
                    title: canConvert ? "Converti in Selezione (1V+1A)" : "Converti in Selezione (solo V1/A1)",
                    icon: .sparkles,
                    iconColor: .systemPurple,
                    isEnabled: canConvert
                ) { [weak self] in
                    self?.onConvertToSelection?(idx)
                })
            }
            if multiCount > 1 {
                items.append(.separator)
                items.append(.action(title: "Elimina \(multiCount) elementi dal Media Pool...", icon: .trash, isDestructive: true) { [weak self] in
                    self?.onDeleteSelectedFromPool?()
                })
            } else if EditorProject.shared.timelines.count > 1 {
                items.append(.separator)
                items.append(.action(title: "Elimina...", icon: .trash, isDestructive: true) { [weak self] in
                    self?.onDeleteTimeline?(idx)
                })
            }

        case .folder(let f):
            let multiCount = isSelected ? (getSelectedDeletableCount?() ?? 0) : 0
            items.append(.header(multiCount > 1 ? "\(multiCount) elementi selezionati" : f.name))
            items.append(.action(title: "Apri cartella", icon: .folder, iconColor: .systemOrange) { [weak self] in
                self?.onOpenFolder?(f)
            })
            items.append(.action(title: "Rinomina cartella...", icon: .pencil) { [weak self] in
                self?.onRenameFolder?(f)
            })
            items.append(.action(title: "Ricollega clip...", icon: .link, iconColor: .systemCyan) { [weak self] in
                self?.onRelinkFolder?(f)
            })
            items.append(.action(title: "Selezione AI cartella...", icon: .wandSparkles, iconColor: .systemPurple) { [weak self] in
                self?.onSmartCullFolder?(f)
            })
            items.append(.separator)
            if multiCount > 1 {
                items.append(.action(title: "Elimina \(multiCount) elementi dal Media Pool...", icon: .trash, isDestructive: true) { [weak self] in
                    self?.onDeleteSelectedFromPool?()
                })
            } else {
                items.append(.action(title: "Elimina cartella...", icon: .trash, isDestructive: true) { [weak self] in
                    self?.onDeleteFolder?(f)
                })
            }

        case .media(let item):
            let selectedItems = getAllSelectedItems?() ?? []
            let multiCount = isSelected ? (getSelectedDeletableCount?() ?? 0) : 0
            let targetItems = (selectedItems.contains(where: { $0.id == item.id }) && selectedItems.count > 1) ? selectedItems : [item]
            items.append(.header(multiCount > 1 ? "\(multiCount) elementi selezionati" : (targetItems.count > 1 ? "\(targetItems.count) elementi selezionati" : item.name)))
            items.append(.action(title: "Inserisci in timeline", icon: .plus, iconColor: .systemCyan) { [weak self] in
                self?.onInsertToTimeline?()
            })

            if item.hasVideo {
                let orientChildren: [VisionMenuItem] = ClipOrientation.allCases.map { orient in
                    .action(title: orient.rawValue, isSelected: item.orientation == orient) { [weak self] in
                        self?.onOrientationChanged?(orient)
                    }
                }
                items.append(.submenu(title: "Orientamento clip", icon: .rotateCw, items: orientChildren))
            }

            if targetItems.count == 1 && multiCount <= 1 {
                items.append(.action(title: "Rinomina...", icon: .pencil) { [weak self] in
                    self?.onRenameMedia?(item)
                })
            }

            if multiCount <= 1 || targetItems.count >= 1 {
                items.append(.action(
                    title: targetItems.count > 1 ? "Ricollega \(targetItems.count) clip..." : "Ricollega clip...",
                    icon: .link,
                    iconColor: .systemCyan
                ) { [weak self] in
                    self?.onRelinkMedia?(targetItems)
                })
                if targetItems.count == 1 {
                    items.append(.action(title: "Sostituisci sorgente...", icon: .arrowLeftRight) { [weak self] in
                        self?.onReplaceMediaSource?(item)
                    })
                }
            }

            if !EditorProject.shared.folders.isEmpty || EditorProject.shared.activeFolderId != nil {
                var folderChildren: [VisionMenuItem] = [
                    .action(title: "Progetto (Root)", icon: .layers) { [weak self] in
                        self?.onMoveToFolder?(nil)
                    }
                ]
                for (f, depth) in EditorProject.shared.flattenedFoldersWithDepth() {
                    let prefix = depth > 0 ? String(repeating: "  ", count: depth) + "↳ " : ""
                    folderChildren.append(.action(title: prefix + f.name, icon: .folder, iconColor: .systemOrange) { [weak self] in
                        self?.onMoveToFolder?(f.id)
                    })
                }
                items.append(.submenu(title: "Sposta in cartella", icon: .folderInput, items: folderChildren))
            }

            items.append(.separator)
            if targetItems.contains(where: { $0.hasVideo }) {
                items.append(.action(title: "Selezione AI...", icon: .wandSparkles, iconColor: .systemPurple) { [weak self] in
                    self?.onSmartCullMedia?(targetItems)
                })
                items.append(.separator)
            }
            let deleteTitle = multiCount > 1
                ? "Elimina \(multiCount) elementi dal Media Pool..."
                : (targetItems.count > 1
                    ? "Elimina \(targetItems.count) elementi dal Media Pool..."
                    : "Elimina dal Media Pool...")
            items.append(.action(title: deleteTitle, icon: .trash, isDestructive: true) { [weak self] in
                if multiCount > 1, let batch = self?.onDeleteSelectedFromPool {
                    batch()
                } else {
                    self?.onDeleteFromPool?()
                }
            })

        case .musicTrack(let tr):
            items.append(.header(tr.displayTitle))
            items.append(.action(title: "Inserisci in timeline", icon: .plus, iconColor: .systemCyan) { [weak self] in
                self?.onInsertMusicTrack?(tr)
            })
            let selectedTracks: [URL] = { [weak self] in
                if let all = self?.getAllSelectedMusicTracks?(), !all.isEmpty, all.contains(where: { $0.id == tr.id }) {
                    return all.map(\.url)
                }
                return [tr.url]
            }()
            var destChildren: [VisionMenuItem] = [
                .action(title: "Progetto (Root)", icon: .layers) { [weak self] in
                    self?.onAddMusicTracksToFolder?(selectedTracks, nil)
                }
            ]
            for (f, depth) in EditorProject.shared.flattenedFoldersWithDepth() {
                let prefix = depth > 0 ? String(repeating: "  ", count: depth) + "↳ " : ""
                destChildren.append(.action(title: prefix + f.name, icon: .folder, iconColor: .systemOrange) { [weak self] in
                    self?.onAddMusicTracksToFolder?(selectedTracks, f.id)
                })
            }
            items.append(.submenu(title: "Aggiungi al progetto in", icon: .folderInput, items: destChildren))
        }

        VisionMenu(items: items).show(for: event, in: self)
    }

    public override func menu(for event: NSEvent) -> NSMenu? {
        nil
    }
}

public final class MediaThumbnailGridView: NSView {
    public var gridItems: [GridCardItem] = [] {
        didSet {
            rebuildGrid()
        }
    }

    public var mediaItems: [MediaItem] {
        get {
            gridItems.compactMap {
                if case .media(let m) = $0 { return m }
                return nil
            }
        }
        set {
            gridItems = newValue.map { .media($0) }
        }
    }

    public var musicTracks: [MusicLibraryTrack] {
        gridItems.compactMap {
            if case .musicTrack(let tr) = $0 { return tr }
            return nil
        }
    }

    public var selectedItemIds: Set<UUID> = [] {
        didSet {
            updateSelectionState()
        }
    }

    public var onClipDoubleClicked: ((MediaItem) -> Void)?
    public var onClipSelected: ((MediaItem, NSEvent.ModifierFlags) -> Void)?
    public var onMusicTrackSelected: ((MusicLibraryTrack, NSEvent.ModifierFlags) -> Void)?
    public var onOrientationChanged: ((MediaItem, ClipOrientation) -> Void)?
    public var onOrientationsChanged: (([MediaItem], ClipOrientation) -> Void)?
    public var onMoveItemToFolder: ((UUID, UUID?) -> Void)?
    public var onMoveItemsToFolder: (([UUID], UUID?) -> Void)?
    public var onInsertToTimeline: ((MediaItem) -> Void)?
    public var onDeleteFromPool: ((MediaItem) -> Void)?
    public var onDeleteItemsFromPool: (([UUID]) -> Void)?
    public var getSelectedPoolCount: (() -> Int)?
    public var onDeleteSelectedPoolItems: (() -> Void)?
    public var onSelectionChanged: ((Set<UUID>) -> Void)?
    private var lastSelectedAnchorId: UUID?
    public var onInsertMusicTrack: ((MusicLibraryTrack) -> Void)?
    public var onAddMusicTracksToFolder: (([URL], UUID?) -> Void)?
    public var onContextMenuRequested: ((NSEvent) -> Void)?
    public var onOpenTimeline: ((TimelineModel, Int) -> Void)?
    public var onRenameTimeline: ((Int) -> Void)?
    public var onDuplicateTimeline: ((Int) -> Void)?
    public var onTimelineSettings: ((TimelineModel, Int) -> Void)?
    public var onConvertToSelection: ((Int) -> Void)?
    public var onConvertToTimeline: ((Int) -> Void)?
    public var onExportTimelineVideo: ((TimelineModel, Int) -> Void)?
    public var onExportTimeline: ((TimelineModel, Int) -> Void)?
    public var onDeleteTimeline: ((Int) -> Void)?
    public var onOpenFolder: ((MediaFolder) -> Void)?
    public var onRenameFolder: ((MediaFolder) -> Void)?
    public var onRelinkFolder: ((MediaFolder) -> Void)?
    public var onSmartCullFolder: ((MediaFolder) -> Void)?
    public var onDeleteFolder: ((MediaFolder) -> Void)?
    public var onSmartCullTimeline: ((TimelineModel) -> Void)?
    public var onCompareSelectionAI: ((TimelineModel) -> Void)?
    public var onSmartCullMedia: (([MediaItem]) -> Void)?
    public var onRenameMedia: ((MediaItem) -> Void)?
    public var onRelinkMedia: (([MediaItem]) -> Void)?
    public var onReplaceMediaSource: ((MediaItem) -> Void)?
    public var onDropItemsIntoFolder: (([UUID], UUID) -> Void)?
    public var onDropFoldersIntoFolder: (([UUID], UUID) -> Void)?
    public var onDropURLsIntoFolder: (([URL], UUID) -> Void)?

    public override func rightMouseDown(with event: NSEvent) {
        onContextMenuRequested?(event)
    }

    public override func menu(for event: NSEvent) -> NSMenu? {
        nil
    }

    private var cardViews: [MediaThumbnailCardView] = []
    private var thumbObserver: Any?
    public let minCardWidth: CGFloat = 130
    public let currentCardHeight: CGFloat = 110
    public let spacing: CGFloat = 10
    public let margin: CGFloat = 12

    public override var isFlipped: Bool { true }

    public var onURLsDropped: (([URL]) -> Void)?
    public var onDropItemsOnGrid: (([UUID]) -> Void)?
    public var onDropFoldersOnGrid: (([UUID]) -> Void)?

    public override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.backgroundColor = NSColor(calibratedWhite: 0.08, alpha: 1.0).cgColor
        registerForDraggedTypes([.fileURL, .URL, NSPasteboard.PasteboardType("NSFilenamesPboardType"), kMediaItemPasteboardType, kFolderPasteboardType])
        thumbObserver = NotificationCenter.default.addObserver(
            forName: ThumbnailCache.thumbnailReadyNotification,
            object: nil,
            queue: .main
        ) { [weak self] notif in
            guard let self = self, let urlPath = notif.userInfo?["urlPath"] as? String else { return }
            for card in self.cardViews {
                card.refreshThumbnailIfMatches(urlPath: urlPath)
            }
        }
    }

    deinit {
        if let obs = thumbObserver {
            NotificationCenter.default.removeObserver(obs)
        }
    }

    required init?(coder: NSCoder) { fatalError() }

    public override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        let pboard = sender.draggingPasteboard
        if pboard.types?.contains(kMediaItemPasteboardType) == true || pboard.types?.contains(kFolderPasteboardType) == true {
            return .move
        }
        let urls = MediaPoolViewController.extractFileURLs(from: pboard)
        if !urls.isEmpty || pboard.types?.contains(.fileURL) == true {
            return .copy
        }
        return []
    }

    public override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        let pboard = sender.draggingPasteboard
        if pboard.types?.contains(kMediaItemPasteboardType) == true || pboard.types?.contains(kFolderPasteboardType) == true {
            return .move
        }
        let urls = MediaPoolViewController.extractFileURLs(from: pboard)
        if !urls.isEmpty || pboard.types?.contains(.fileURL) == true {
            return .copy
        }
        return []
    }

    public override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        let pboard = sender.draggingPasteboard
        var ids: [UUID] = []
        var folderIds: [UUID] = []
        if let pbItems = pboard.pasteboardItems {
            for item in pbItems {
                if let str = item.string(forType: kFolderPasteboardType), let uuid = UUID(uuidString: str) {
                    folderIds.append(uuid)
                }
                if let str = item.string(forType: kMediaItemPasteboardType), let uuid = UUID(uuidString: str) {
                    ids.append(uuid)
                }
            }
        }
        if !folderIds.isEmpty {
            onDropFoldersOnGrid?(folderIds)
            return true
        }
        if !ids.isEmpty {
            onDropItemsOnGrid?(ids)
            return true
        }
        let urls = MediaPoolViewController.extractFileURLs(from: pboard)
        if !urls.isEmpty {
            onURLsDropped?(urls)
            return true
        }
        return false
    }

    public override func viewDidMoveToSuperview() {
        super.viewDidMoveToSuperview()
        if let clipView = superview as? NSClipView {
            clipView.postsBoundsChangedNotifications = true
            NotificationCenter.default.addObserver(
                self,
                selector: #selector(handleSuperviewBoundsChanged),
                name: NSView.boundsDidChangeNotification,
                object: clipView
            )
            updateLayoutForCurrentWidth()
        }
    }

    @objc private func handleSuperviewBoundsChanged() {
        updateLayoutForCurrentWidth()
    }

    public var calculatedTotalHeight: CGFloat {
        guard !gridItems.isEmpty else { return 240 }
        let width = bounds.width > 0 ? bounds.width : 320
        let availableWidth = max(minCardWidth, width - margin * 2)
        let cols = max(1, Int((availableWidth + spacing) / (minCardWidth + spacing)))
        let rows = (gridItems.count + cols - 1) / cols
        let height = margin * 2 + CGFloat(rows) * currentCardHeight + CGFloat(max(0, rows - 1)) * spacing + 30
        return max(240, height)
    }

    public override var intrinsicContentSize: NSSize {
        NSSize(width: bounds.width > 0 ? bounds.width : 320, height: calculatedTotalHeight)
    }

    public func updateLayoutForCurrentWidth() {
        guard let clipView = superview as? NSClipView ?? superview else { return }
        let targetWidth = max(240, clipView.bounds.width)
        if abs(frame.width - targetWidth) > 1 {
            frame.size.width = targetWidth
        }
        let targetHeight = calculatedTotalHeight
        if abs(frame.height - targetHeight) > 1 {
            frame.size.height = targetHeight
        }
        layoutCards()
    }

    private func rebuildGrid() {
        cardViews.forEach { $0.removeFromSuperview() }
        cardViews.removeAll()

        for (index, item) in gridItems.enumerated() {
            let card = MediaThumbnailCardView(gridItem: item, sequenceNumber: index + 1)

            card.onSelected = { [weak self, weak card] modifiers in
                guard let self = self, let card = card else { return }
                let itemId = card.gridItem.id
                let isShift = modifiers.contains(.shift)
                let isCmd = modifiers.contains(.command)

                if isShift,
                   let anchorId = self.lastSelectedAnchorId,
                   let anchorIdx = self.gridItems.firstIndex(where: { $0.id == anchorId }),
                   let targetIdx = self.gridItems.firstIndex(where: { $0.id == itemId }) {
                    let lo = min(anchorIdx, targetIdx)
                    let hi = max(anchorIdx, targetIdx)
                    let rangeIds = Set(self.gridItems[lo...hi].map(\.id))
                    if isCmd {
                        self.selectedItemIds.formUnion(rangeIds)
                    } else {
                        self.selectedItemIds = rangeIds
                    }
                } else if isCmd || isShift {
                    if self.selectedItemIds.contains(itemId) {
                        self.selectedItemIds.remove(itemId)
                    } else {
                        self.selectedItemIds.insert(itemId)
                    }
                    self.lastSelectedAnchorId = itemId
                } else {
                    self.selectedItemIds = [itemId]
                    self.lastSelectedAnchorId = itemId
                }

                self.onSelectionChanged?(self.selectedItemIds)
                if case .media(let m) = card.gridItem {
                    self.onClipSelected?(m, modifiers)
                } else if case .musicTrack(let tr) = card.gridItem {
                    self.onMusicTrackSelected?(tr, modifiers)
                }
            }

            card.getAllSelectedItems = { [weak self] in
                guard let self = self else { return [] }
                return self.mediaItems.filter { self.selectedItemIds.contains($0.id) }
            }

            card.getAllSelectedMusicTracks = { [weak self] in
                guard let self = self else { return [] }
                return self.musicTracks.filter { self.selectedItemIds.contains($0.stableUUID) }
            }

            card.canTriggerSlowClickRename = { [weak self, weak card] in
                guard let self = self, let card = card else { return false }
                return self.selectedItemIds.count == 1 && self.selectedItemIds.contains(card.gridItem.id)
            }

            card.onSlowClickRenameRequested = { [weak self, weak card] in
                guard let self = self, let card = card else { return }
                guard self.selectedItemIds.count == 1 && self.selectedItemIds.contains(card.gridItem.id) else { return }
                switch card.gridItem {
                case .timeline(_, let idx):
                    self.onRenameTimeline?(idx)
                case .folder(let f):
                    self.onRenameFolder?(f)
                case .media(let m):
                    self.onRenameMedia?(m)
                case .musicTrack:
                    break
                }
            }

            card.onDoubleClicked = { [weak self, weak card] in
                guard let self = self, let card = card else { return }
                switch card.gridItem {
                case .media(let m):
                    self.onClipDoubleClicked?(m)
                case .timeline(let tl, let idx):
                    self.onOpenTimeline?(tl, idx)
                case .folder(let f):
                    self.onOpenFolder?(f)
                case .musicTrack(let tr):
                    self.onInsertMusicTrack?(tr)
                }
            }

            card.onOrientationChanged = { [weak self, weak card] orient in
                guard let self = self, let card = card else { return }
                if case .media(let m) = card.gridItem {
                    let selectedMedia = self.mediaItems.filter { self.selectedItemIds.contains($0.id) && $0.hasVideo }
                    let targets = (selectedMedia.contains(where: { $0.id == m.id }) && selectedMedia.count > 1) ? selectedMedia : [m]
                    if let multiHandler = self.onOrientationsChanged {
                        multiHandler(targets, orient)
                    } else {
                        for target in targets {
                            self.onOrientationChanged?(target, orient)
                        }
                    }
                }
            }

            card.onMoveToFolder = { [weak self, weak card] targetFolderId in
                guard let self = self, let card = card else { return }
                if case .media(let m) = card.gridItem {
                    let selectedIds = self.mediaItems
                        .filter { self.selectedItemIds.contains($0.id) }
                        .map(\.id)
                    let idsToMove = (selectedIds.contains(m.id) && selectedIds.count > 1) ? selectedIds : [m.id]
                    if let moveMany = self.onMoveItemsToFolder {
                        moveMany(idsToMove, targetFolderId)
                    } else {
                        for id in idsToMove {
                            self.onMoveItemToFolder?(id, targetFolderId)
                        }
                    }
                }
            }

            card.onInsertMusicTrack = { [weak self] tr in
                self?.onInsertMusicTrack?(tr)
            }

            card.onAddMusicTracksToFolder = { [weak self] urls, folderId in
                self?.onAddMusicTracksToFolder?(urls, folderId)
            }

            card.onInsertToTimeline = { [weak self, weak card] in
                guard let self = self, let card = card else { return }
                if case .media(let m) = card.gridItem {
                    self.onInsertToTimeline?(m)
                }
            }

            card.getSelectedDeletableCount = { [weak self] in
                self?.getSelectedPoolCount?() ?? 0
            }

            card.onDeleteSelectedFromPool = { [weak self] in
                self?.onDeleteSelectedPoolItems?()
            }

            card.onDeleteFromPool = { [weak self, weak card] in
                guard let self = self, let card = card else { return }
                if case .media(let m) = card.gridItem {
                    let selectedIds = self.mediaItems
                        .filter { self.selectedItemIds.contains($0.id) }
                        .map(\.id)
                    let idsToDelete = (selectedIds.contains(m.id) && selectedIds.count > 1) ? selectedIds : [m.id]
                    if let deleteMany = self.onDeleteItemsFromPool {
                        deleteMany(idsToDelete)
                    } else {
                        for id in idsToDelete {
                            if let item = self.mediaItems.first(where: { $0.id == id }) {
                                self.onDeleteFromPool?(item)
                            }
                        }
                    }
                }
            }

            card.onOpenTimeline = { [weak self] tl, idx in
                self?.onOpenTimeline?(tl, idx)
            }
            card.onRenameTimeline = { [weak self] idx in
                self?.onRenameTimeline?(idx)
            }
            card.onDuplicateTimeline = { [weak self] idx in
                self?.onDuplicateTimeline?(idx)
            }
            card.onTimelineSettings = { [weak self] tl, idx in
                self?.onTimelineSettings?(tl, idx)
            }
            card.onConvertToSelection = { [weak self] idx in
                self?.onConvertToSelection?(idx)
            }
            card.onConvertToTimeline = { [weak self] idx in
                self?.onConvertToTimeline?(idx)
            }
            card.onExportTimelineVideo = { [weak self] tl, idx in
                self?.onExportTimelineVideo?(tl, idx)
            }
            card.onExportTimeline = { [weak self] tl, idx in
                self?.onExportTimeline?(tl, idx)
            }
            card.onDeleteTimeline = { [weak self] idx in
                self?.onDeleteTimeline?(idx)
            }
            card.onOpenFolder = { [weak self] f in
                self?.onOpenFolder?(f)
            }
            card.onRenameFolder = { [weak self] f in
                self?.onRenameFolder?(f)
            }
            card.onRelinkFolder = { [weak self] f in
                self?.onRelinkFolder?(f)
            }
            card.onSmartCullFolder = { [weak self] f in
                self?.onSmartCullFolder?(f)
            }
            card.onSmartCullTimeline = { [weak self] tl in
                self?.onSmartCullTimeline?(tl)
            }
            card.onCompareSelectionAI = { [weak self] tl in
                self?.onCompareSelectionAI?(tl)
            }
            card.onSmartCullMedia = { [weak self] items in
                self?.onSmartCullMedia?(items)
            }
            card.onDeleteFolder = { [weak self] f in
                self?.onDeleteFolder?(f)
            }
            card.onRenameMedia = { [weak self] m in
                self?.onRenameMedia?(m)
            }
            card.onRelinkMedia = { [weak self] items in
                self?.onRelinkMedia?(items)
            }
            card.onReplaceMediaSource = { [weak self] m in
                self?.onReplaceMediaSource?(m)
            }
            card.onDropItemsIntoFolder = { [weak self] ids, fId in
                self?.onDropItemsIntoFolder?(ids, fId)
            }
            card.onDropFoldersIntoFolder = { [weak self] folderIds, fId in
                self?.onDropFoldersIntoFolder?(folderIds, fId)
            }
            card.onDropURLsIntoFolder = { [weak self] urls, fId in
                self?.onDropURLsIntoFolder?(urls, fId)
            }

            addSubview(card)
            cardViews.append(card)
        }

        updateSelectionState()
        updateLayoutForCurrentWidth()
    }

    private func updateSelectionState() {
        for card in cardViews {
            card.isSelected = selectedItemIds.contains(card.gridItem.id)
        }
    }

    public func refreshAllThumbnails() {
        for card in cardViews {
            card.refreshMediaThumbnail()
        }
    }

    public func scrollToItem(id: UUID) {
        layoutSubtreeIfNeeded()
        guard let card = cardViews.first(where: { $0.gridItem.id == id }) else { return }
        scrollToVisible(card.frame.insetBy(dx: 0, dy: -8))
    }

    public func beginInlineRename(forItemId id: UUID, initialText: String, onCommit: @escaping (String) -> Void) {
        guard let card = cardViews.first(where: { $0.gridItem.id == id }) else { return }
        scrollToVisible(card.frame)
        card.beginInlineTitleRename(initialText: initialText, onCommit: onCommit)
    }

    private func layoutCards() {
        guard !cardViews.isEmpty else { return }
        let totalWidth = max(minCardWidth, bounds.width > 0 ? bounds.width : 320)
        let availableWidth = max(minCardWidth, totalWidth - margin * 2)

        let cols = max(1, Int((availableWidth + spacing) / (minCardWidth + spacing)))
        let cardWidth = (availableWidth - CGFloat(cols - 1) * spacing) / CGFloat(cols)

        for (idx, card) in cardViews.enumerated() {
            let col = idx % cols
            let row = idx / cols
            let x = margin + CGFloat(col) * (cardWidth + spacing)
            let y = margin + CGFloat(row) * (currentCardHeight + spacing)
            card.frame = NSRect(x: x, y: y, width: cardWidth, height: currentCardHeight)
        }
    }
}
