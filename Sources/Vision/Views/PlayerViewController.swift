import AppKit
import AVKit
import AVFoundation

public final class PlayerViewController: NSViewController {
    public let playerView = AVPlayerView()
    public private(set) var playbackController: PlaybackController

    private let playPauseButton = IconActionButton(toolTip: "Play / Pausa (Spazio)", isToggleMode: false)
    private let stepBackButton = IconActionButton(toolTip: "Passo indietro 1 frame (←)", isToggleMode: false)
    private let stepForwardButton = IconActionButton(toolTip: "Passo avanti 1 frame (→)", isToggleMode: false)
    private let timecodeLabel = NSTextField(labelWithString: "00:00:00:00")
    private let durationLabel = NSTextField(labelWithString: "/ 00:00:00:00")

    // Color Grade Bypass (short-click) + LUT Selector (long-press)
    private let lutToggleButton = IconActionButton(toolTip: "Color Grade (Click / ⇧D: ON/OFF oltre la LUT di base • Pressione lunga: Scegli LUT)")
    private var lutPopover: NSPopover?
    // Top-right Inspector Toggle Button (aligned with "Adatta ▾")
    private let viewerInspectorButton = IconActionButton(toolTip: "Mostra / nascondi Inspector (⌘I)")
    public var onInspectorToggleClicked: (() -> Void)?

    // Proxy Playback Controls
    private let proxyToggleButton = IconActionButton(toolTip: "Riproduzione Proxy")
    private let proxyBadgeLabel = NSTextField(labelWithString: "⚡ PROXY")
    private let speedBadgeLabel = NSTextField(labelWithString: "")
    public var onProxyToggled: (() -> Void)?
    public var hasAnyProxyProvider: (() -> Bool)?

    // Full Screen Button
    private let fullScreenButton = IconActionButton(toolTip: "Schermo Intero (⌘F)", isToggleMode: false)
    private var fullScreenController: FullScreenPlayerWindowController?

    // Video Canvas Frame Box (with gray workspace around it) + Zoom/Pan support
    private let workspaceView = NSView()
    private let videoFrameBox = NSView()
    private let zoomHostView = NSView()
    private let freezeFrameOverlay = NSView()
    private let albumFrameOverlay = NSImageView()
    private let albumEmptyLabel = NSTextField(labelWithString: "Nessun marcatore video (M) per l'Album")
    private let albumBadgeLabel = NSTextField(labelWithString: "")
    public private(set) var isAlbumPreviewActive: Bool = false
    private var albumRenderTask: Task<Void, Never>?
    private var currentAlbumBlock: TimelineModel.AlbumFrameBlock?
    private var currentAlbumTotalCount: Int = 0
    private let interactionOverlay = ViewerZoomInteractionView()
    private let zoomButton = FlatButton(title: "Adatta ▾")
    private var zoomMenu: VisionMenu?
    private var currentAspectRatio: CGFloat = 1920.0 / 1080.0

    // Hybrid Dual-Resolution Viewer state & controls
    private var isHybridMode: Bool = false
    private var hybridPrimaryFormat: TimelineFormat = .fhdLandscape
    private var hybridSecondaryFormat: TimelineFormat = .fhdVertical
    private var hybridViewerMode: HybridViewerMode = .primary
    private var hybridActiveEditingSlot: TimelineResolutionSlot = .primary
    private var dualLayout: DualViewportLayout? = nil
    private let hybridModeContainer = NSView()
    private let hybridR1Btn = FlatButton(title: "R1 16:9")
    private let hybridR2Btn = FlatButton(title: "R2 9:16")
    private let hybridBothBtn = FlatButton(title: "Entrambi")
    private let dualR1Overlay = NSView()
    private let dualR2Overlay = NSView()
    private let dualR1Badge = NSTextField(labelWithString: "R1")
    private let dualR2Badge = NSTextField(labelWithString: "R2")
    public var onHybridViewerModeSelected: ((HybridViewerMode) -> Void)?
    public var onHybridEditingSlotSelected: ((TimelineResolutionSlot) -> Void)?

    // Dual-Frame Slip Preview Overlay (Tab + Drag) — nello spazio di un singolo frame normale, zero resize/flicker
    private let slipPreviewContainer = NSView()
    private let slipHeaderLabel = NSTextField(labelWithString: "")
    private let slipInCanvasView = NSView()
    private let slipOutCanvasView = NSView()
    private let slipInTimeLabel = NSTextField(labelWithString: "IN")
    private let slipOutTimeLabel = NSTextField(labelWithString: "OUT")
    private var slipGenerator: AVAssetImageGenerator?
    private var slipGeneratorURL: URL?
    private var slipRequestToken: Int = 0
    private var isSlipDecodeInFlight: Bool = false
    private var pendingSlipRequest: (url: URL, inSec: Double, outSec: Double, fps: Double)?

    // Source Clip Preview Overlay (click su una clip nel Media Pool)
    public private(set) var isSourcePreviewActive: Bool = false
    public private(set) var sourcePreviewMediaId: UUID? = nil
    public private(set) var sourcePreviewTimelineId: UUID? = nil
    private var sourcePreviewTimelineSignature: String? = nil
    private var gridPreviewBuildTask: Task<Void, Never>? = nil
    private let sourcePreviewContainer = NSView()
    private let sourcePlayerView = AVPlayerView()
    private let sourceAudioPlaceholder = NSView()
    private let sourceAudioArtworkView = NSImageView()
    private let sourceAudioTitleLabel = NSTextField(labelWithString: "")
    private let sourceAudioSubtitleLabel = NSTextField(labelWithString: "")
    private let sourceAudioWaveformView = SourceAudioWaveformView()
    private let sourceAudioPlayButton = FlatButton(title: "▶  Riproduci")
    private let sourceOfflineOverlay = NSView()
    private let sourceOfflineTitleLabel = NSTextField(labelWithString: "MEDIA OFFLINE")
    private let sourceOfflinePathLabel = NSTextField(labelWithString: "")
    private var sourceWaveformObserver: Any?
    private let sourceTitlePill = NSView()
    private let sourceTitleLabel = NSTextField(labelWithString: "")
    private let sourceCloseButton = FlatButton(title: "✕")
    private let sourceScrubBar = SourceClipScrubBar()
    private var sourcePlayer: AVPlayer?
    private var sourcePlaybackRate: Float = 1.0
    private var sourceDurationSeconds: Double = 1.0
    private var sourceTimeObserver: Any?
    private var sourceEndObserver: Any?
    private var isScrubbingSourceBar: Bool = false

    public private(set) var isZoomFitMode: Bool = true
    public private(set) var zoomScale: CGFloat = 1.0
    private var zoomPanOffset: CGPoint = .zero

    public init(playbackController: PlaybackController) {
        self.playbackController = playbackController
        super.init(nibName: nil, bundle: nil)
    }

    public func switchPlaybackController(_ newController: PlaybackController) {
        self.playbackController = newController
        self.playerView.player = newController.player
        setupControllerBindings()
        updateTimeDisplay()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    public override func loadView() {
        let root = NSView()
        root.wantsLayer = true
        root.layer?.backgroundColor = NSColor(calibratedWhite: 0.08, alpha: 1.0).cgColor

        // Workspace View
        workspaceView.translatesAutoresizingMaskIntoConstraints = false
        workspaceView.wantsLayer = true
        workspaceView.layer?.backgroundColor = NSColor(calibratedWhite: 0.075, alpha: 1.0).cgColor
        workspaceView.layer?.masksToBounds = true
        root.addSubview(workspaceView)

        // Video Frame Box (frame managed dynamically by viewer zoom & pan so the canvas itself resizes and moves)
        videoFrameBox.translatesAutoresizingMaskIntoConstraints = true
        videoFrameBox.autoresizingMask = []
        videoFrameBox.wantsLayer = true
        videoFrameBox.layer?.backgroundColor = NSColor.black.cgColor
        videoFrameBox.layer?.masksToBounds = true
        videoFrameBox.layer?.borderWidth = 0.0
        videoFrameBox.layer?.shadowColor = NSColor.black.cgColor
        videoFrameBox.layer?.shadowOpacity = 0.6
        videoFrameBox.layer?.shadowOffset = CGSize(width: 0, height: -3)
        videoFrameBox.layer?.shadowRadius = 10
        workspaceView.addSubview(videoFrameBox)

        // Host filling videoFrameBox
        zoomHostView.wantsLayer = true
        zoomHostView.translatesAutoresizingMaskIntoConstraints = false
        videoFrameBox.addSubview(zoomHostView)

        // Player View inside zoomHostView
        playerView.translatesAutoresizingMaskIntoConstraints = false
        playerView.wantsLayer = true
        playerView.player = playbackController.player
        playerView.controlsStyle = .none
        playerView.showsFullScreenToggleButton = false
        playerView.videoGravity = .resizeAspect

        // Remove Apple Live Text / OCR / Visual Look Up icon (the "cosetto in basso")
        if #available(macOS 13.0, *) {
            playerView.allowsVideoFrameAnalysis = false
        }

        zoomHostView.addSubview(playerView)

        // Still-frame layer overlay holds trimmed frame across AVPlayerItem reloads without affecting Auto Layout size
        freezeFrameOverlay.translatesAutoresizingMaskIntoConstraints = false
        freezeFrameOverlay.wantsLayer = true
        freezeFrameOverlay.layer?.backgroundColor = NSColor.black.cgColor
        freezeFrameOverlay.layer?.contentsGravity = .resizeAspect
        freezeFrameOverlay.layer?.masksToBounds = true
        freezeFrameOverlay.isHidden = true
        zoomHostView.addSubview(freezeFrameOverlay)

        // Full-Resolution Album Frame Overlay (zoom/pan + native aspect ratio + LUT, no playback)
        albumFrameOverlay.translatesAutoresizingMaskIntoConstraints = false
        albumFrameOverlay.wantsLayer = true
        albumFrameOverlay.layer?.backgroundColor = NSColor.black.cgColor
        albumFrameOverlay.imageScaling = .scaleProportionallyUpOrDown
        albumFrameOverlay.isHidden = true
        zoomHostView.addSubview(albumFrameOverlay)

        albumEmptyLabel.translatesAutoresizingMaskIntoConstraints = false
        albumEmptyLabel.font = NSFont.systemFont(ofSize: 13, weight: .semibold)
        albumEmptyLabel.textColor = .secondaryLabelColor
        albumEmptyLabel.alignment = .center
        albumEmptyLabel.isHidden = true
        zoomHostView.addSubview(albumEmptyLabel)

        albumBadgeLabel.translatesAutoresizingMaskIntoConstraints = false
        albumBadgeLabel.wantsLayer = true
        albumBadgeLabel.layer?.backgroundColor = NSColor(calibratedRed: 0.08, green: 0.14, blue: 0.18, alpha: 0.92).cgColor
        albumBadgeLabel.layer?.borderColor = NSColor.systemCyan.withAlphaComponent(0.5).cgColor
        albumBadgeLabel.layer?.borderWidth = 1.0
        albumBadgeLabel.layer?.cornerRadius = 4
        albumBadgeLabel.textColor = .systemCyan
        albumBadgeLabel.font = NSFont.monospacedDigitSystemFont(ofSize: 10.5, weight: .semibold)
        albumBadgeLabel.alignment = .center
        albumBadgeLabel.isHidden = true
        workspaceView.addSubview(albumBadgeLabel)

        // Interactive overlay across entire workspace for mouse scroll zoom & canvas grab pan
        interactionOverlay.translatesAutoresizingMaskIntoConstraints = false
        interactionOverlay.onScrollZoom = { [weak self] deltaY, pointInView, isPrecise in
            self?.handleScrollZoom(deltaY: deltaY, anchorPoint: pointInView, isPrecise: isPrecise)
        }
        interactionOverlay.onPanDelta = { [weak self] dx, dy in
            self?.handlePanDelta(dx: dx, dy: dy)
        }
        interactionOverlay.onDoubleClickReset = { [weak self] in
            self?.setViewerZoomFit()
        }
        interactionOverlay.onSingleClick = { [weak self] pt in
            self?.handleDualViewerSingleClick(at: pt)
        }
        workspaceView.addSubview(interactionOverlay)

        // Dual View non-interactive borders & badges (positioned over videoFrameBox in applyZoomHostLayout)
        for (overlay, badge) in [(dualR1Overlay, dualR1Badge), (dualR2Overlay, dualR2Badge)] {
            overlay.translatesAutoresizingMaskIntoConstraints = true
            overlay.autoresizingMask = []
            overlay.wantsLayer = true
            overlay.layer?.backgroundColor = NSColor.clear.cgColor
            overlay.layer?.borderColor = NSColor(calibratedWhite: 0.45, alpha: 0.55).cgColor
            overlay.layer?.borderWidth = 1.0
            overlay.isHidden = true

            badge.translatesAutoresizingMaskIntoConstraints = false
            badge.wantsLayer = true
            badge.layer?.backgroundColor = NSColor(calibratedWhite: 0.08, alpha: 0.88).cgColor
            badge.layer?.cornerRadius = 4
            badge.font = NSFont.monospacedDigitSystemFont(ofSize: 10.5, weight: .bold)
            badge.alignment = .left
            overlay.addSubview(badge)
            NSLayoutConstraint.activate([
                badge.topAnchor.constraint(equalTo: overlay.topAnchor, constant: 6),
                badge.leadingAnchor.constraint(equalTo: overlay.leadingAnchor, constant: 6)
            ])
            videoFrameBox.addSubview(overlay)
        }

        setupSlipPreviewOverlay()
        videoFrameBox.addSubview(slipPreviewContainer)

        setupSourcePreviewOverlay()
        workspaceView.addSubview(sourcePreviewContainer)
        workspaceView.addSubview(sourceTitlePill)
        workspaceView.addSubview(sourceCloseButton)
        workspaceView.addSubview(sourceScrubBar)

        // Floating Proxy Active Indicator Badge (top-right inside workspace)
        proxyBadgeLabel.translatesAutoresizingMaskIntoConstraints = false
        proxyBadgeLabel.wantsLayer = true
        proxyBadgeLabel.layer?.backgroundColor = NSColor(calibratedRed: 0.0, green: 0.75, blue: 0.45, alpha: 0.9).cgColor
        proxyBadgeLabel.layer?.cornerRadius = 4
        proxyBadgeLabel.textColor = .white
        proxyBadgeLabel.font = NSFont.systemFont(ofSize: 10, weight: .bold)
        proxyBadgeLabel.alignment = .center
        proxyBadgeLabel.isHidden = true
        workspaceView.addSubview(proxyBadgeLabel)

        // Floating Fast-Forward Speed Badge (top-center inside workspace for 2x / 4x)
        speedBadgeLabel.translatesAutoresizingMaskIntoConstraints = false
        speedBadgeLabel.wantsLayer = true
        speedBadgeLabel.layer?.backgroundColor = NSColor(calibratedRed: 0.95, green: 0.58, blue: 0.08, alpha: 0.94).cgColor
        speedBadgeLabel.layer?.cornerRadius = 4
        speedBadgeLabel.textColor = .black
        speedBadgeLabel.font = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .heavy)
        speedBadgeLabel.alignment = .center
        speedBadgeLabel.isHidden = true
        workspaceView.addSubview(speedBadgeLabel)

        // Top-left Viewer Zoom Dropdown Button inside workspaceView
        zoomButton.translatesAutoresizingMaskIntoConstraints = false
        zoomButton.font = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .semibold)
        zoomButton.toolTip = "Zoom Viewer (Scroll: Zoom, Trascina: Sposta, Z / Doppio click: Adatta)"
        zoomButton.target = self
        zoomButton.action = #selector(onZoomDropdownClicked)
        workspaceView.addSubview(zoomButton)

        // Top-right Inspector Toggle Button inside workspaceView (aligned with "Adatta ▾")
        viewerInspectorButton.translatesAutoresizingMaskIntoConstraints = false
        viewerInspectorButton.image = Lucide.template(.slidersHorizontal, size: 15)
        viewerInspectorButton.activeTintColor = .systemCyan
        viewerInspectorButton.target = self
        viewerInspectorButton.action = #selector(onViewerInspectorBtnClicked)
        workspaceView.addSubview(viewerInspectorButton)

        // Hybrid Dual-Resolution Mode Pill Bar (next to zoomButton, visible only when isHybridMode == true)
        hybridModeContainer.translatesAutoresizingMaskIntoConstraints = false
        hybridModeContainer.wantsLayer = true
        hybridModeContainer.layer?.backgroundColor = NSColor(calibratedWhite: 0.11, alpha: 0.92).cgColor
        hybridModeContainer.layer?.borderColor = NSColor(calibratedWhite: 0.25, alpha: 0.85).cgColor
        hybridModeContainer.layer?.borderWidth = 1.0
        hybridModeContainer.layer?.cornerRadius = 5
        hybridModeContainer.isHidden = true

        hybridR1Btn.font = NSFont.monospacedDigitSystemFont(ofSize: 10.5, weight: .semibold)
        hybridR2Btn.font = NSFont.monospacedDigitSystemFont(ofSize: 10.5, weight: .semibold)
        hybridBothBtn.font = NSFont.systemFont(ofSize: 10.5, weight: .semibold)
        hybridR1Btn.toolTip = "Mostra risoluzione primaria (R1)"
        hybridR2Btn.toolTip = "Mostra risoluzione secondaria (R2)"
        hybridBothBtn.toolTip = "Mostra entrambe le risoluzioni affiancate"
        hybridR1Btn.target = self
        hybridR1Btn.action = #selector(onHybridR1Clicked)
        hybridR2Btn.target = self
        hybridR2Btn.action = #selector(onHybridR2Clicked)
        hybridBothBtn.target = self
        hybridBothBtn.action = #selector(onHybridBothClicked)

        let hybridStack = NSStackView(views: [hybridR1Btn, hybridR2Btn, hybridBothBtn])
        hybridStack.translatesAutoresizingMaskIntoConstraints = false
        hybridStack.orientation = .horizontal
        hybridStack.spacing = 3
        hybridStack.alignment = .centerY
        hybridModeContainer.addSubview(hybridStack)
        NSLayoutConstraint.activate([
            hybridStack.topAnchor.constraint(equalTo: hybridModeContainer.topAnchor, constant: 2),
            hybridStack.bottomAnchor.constraint(equalTo: hybridModeContainer.bottomAnchor, constant: -2),
            hybridStack.leadingAnchor.constraint(equalTo: hybridModeContainer.leadingAnchor, constant: 3),
            hybridStack.trailingAnchor.constraint(equalTo: hybridModeContainer.trailingAnchor, constant: -3)
        ])
        workspaceView.addSubview(hybridModeContainer)

        // Transport Bar
        let transportBar = NSView()
        transportBar.translatesAutoresizingMaskIntoConstraints = false
        transportBar.wantsLayer = true
        transportBar.layer?.backgroundColor = NSColor(calibratedWhite: 0.105, alpha: 1.0).cgColor
        root.addSubview(transportBar)

        setupTransportBar(transportBar)

        NSLayoutConstraint.activate([
            workspaceView.topAnchor.constraint(equalTo: root.topAnchor),
            workspaceView.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            workspaceView.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            workspaceView.bottomAnchor.constraint(equalTo: transportBar.topAnchor),

            zoomHostView.topAnchor.constraint(equalTo: videoFrameBox.topAnchor),
            zoomHostView.leadingAnchor.constraint(equalTo: videoFrameBox.leadingAnchor),
            zoomHostView.trailingAnchor.constraint(equalTo: videoFrameBox.trailingAnchor),
            zoomHostView.bottomAnchor.constraint(equalTo: videoFrameBox.bottomAnchor),

            playerView.topAnchor.constraint(equalTo: zoomHostView.topAnchor),
            playerView.leadingAnchor.constraint(equalTo: zoomHostView.leadingAnchor),
            playerView.trailingAnchor.constraint(equalTo: zoomHostView.trailingAnchor),
            playerView.bottomAnchor.constraint(equalTo: zoomHostView.bottomAnchor),

            freezeFrameOverlay.topAnchor.constraint(equalTo: zoomHostView.topAnchor),
            freezeFrameOverlay.leadingAnchor.constraint(equalTo: zoomHostView.leadingAnchor),
            freezeFrameOverlay.trailingAnchor.constraint(equalTo: zoomHostView.trailingAnchor),
            freezeFrameOverlay.bottomAnchor.constraint(equalTo: zoomHostView.bottomAnchor),

            albumFrameOverlay.topAnchor.constraint(equalTo: zoomHostView.topAnchor),
            albumFrameOverlay.leadingAnchor.constraint(equalTo: zoomHostView.leadingAnchor),
            albumFrameOverlay.trailingAnchor.constraint(equalTo: zoomHostView.trailingAnchor),
            albumFrameOverlay.bottomAnchor.constraint(equalTo: zoomHostView.bottomAnchor),

            albumEmptyLabel.centerXAnchor.constraint(equalTo: zoomHostView.centerXAnchor),
            albumEmptyLabel.centerYAnchor.constraint(equalTo: zoomHostView.centerYAnchor),

            albumBadgeLabel.topAnchor.constraint(equalTo: workspaceView.topAnchor, constant: 10),
            albumBadgeLabel.trailingAnchor.constraint(equalTo: workspaceView.trailingAnchor, constant: -10),
            albumBadgeLabel.heightAnchor.constraint(equalToConstant: 22),
            albumBadgeLabel.widthAnchor.constraint(greaterThanOrEqualToConstant: 110),

            interactionOverlay.topAnchor.constraint(equalTo: workspaceView.topAnchor),
            interactionOverlay.leadingAnchor.constraint(equalTo: workspaceView.leadingAnchor),
            interactionOverlay.trailingAnchor.constraint(equalTo: workspaceView.trailingAnchor),
            interactionOverlay.bottomAnchor.constraint(equalTo: workspaceView.bottomAnchor),

            slipPreviewContainer.topAnchor.constraint(equalTo: videoFrameBox.topAnchor),
            slipPreviewContainer.leadingAnchor.constraint(equalTo: videoFrameBox.leadingAnchor),
            slipPreviewContainer.trailingAnchor.constraint(equalTo: videoFrameBox.trailingAnchor),
            slipPreviewContainer.bottomAnchor.constraint(equalTo: videoFrameBox.bottomAnchor),

            sourcePreviewContainer.topAnchor.constraint(equalTo: workspaceView.topAnchor),
            sourcePreviewContainer.leadingAnchor.constraint(equalTo: workspaceView.leadingAnchor),
            sourcePreviewContainer.trailingAnchor.constraint(equalTo: workspaceView.trailingAnchor),
            sourcePreviewContainer.bottomAnchor.constraint(equalTo: sourceScrubBar.topAnchor, constant: -4),

            sourceTitlePill.topAnchor.constraint(equalTo: workspaceView.topAnchor, constant: 10),
            sourceTitlePill.leadingAnchor.constraint(equalTo: workspaceView.leadingAnchor, constant: 10),
            sourceTitlePill.trailingAnchor.constraint(lessThanOrEqualTo: sourceCloseButton.leadingAnchor, constant: -10),
            sourceTitlePill.heightAnchor.constraint(equalToConstant: 24),

            sourceCloseButton.topAnchor.constraint(equalTo: workspaceView.topAnchor, constant: 10),
            sourceCloseButton.trailingAnchor.constraint(equalTo: workspaceView.trailingAnchor, constant: -10),
            sourceCloseButton.widthAnchor.constraint(equalToConstant: 26),
            sourceCloseButton.heightAnchor.constraint(equalToConstant: 24),

            sourceScrubBar.leadingAnchor.constraint(equalTo: workspaceView.leadingAnchor, constant: 10),
            sourceScrubBar.trailingAnchor.constraint(equalTo: workspaceView.trailingAnchor, constant: -10),
            sourceScrubBar.bottomAnchor.constraint(equalTo: workspaceView.bottomAnchor, constant: -8),
            sourceScrubBar.heightAnchor.constraint(equalToConstant: 30),

            proxyBadgeLabel.topAnchor.constraint(equalTo: workspaceView.topAnchor, constant: 10),
            proxyBadgeLabel.trailingAnchor.constraint(equalTo: workspaceView.trailingAnchor, constant: -10),
            proxyBadgeLabel.widthAnchor.constraint(equalToConstant: 72),
            proxyBadgeLabel.heightAnchor.constraint(equalToConstant: 20),

            speedBadgeLabel.topAnchor.constraint(equalTo: workspaceView.topAnchor, constant: 10),
            speedBadgeLabel.centerXAnchor.constraint(equalTo: workspaceView.centerXAnchor),
            speedBadgeLabel.widthAnchor.constraint(greaterThanOrEqualToConstant: 44),
            speedBadgeLabel.heightAnchor.constraint(equalToConstant: 20),

            zoomButton.topAnchor.constraint(equalTo: workspaceView.topAnchor, constant: 10),
            zoomButton.leadingAnchor.constraint(equalTo: workspaceView.leadingAnchor, constant: 10),
            zoomButton.heightAnchor.constraint(equalToConstant: 24),
            zoomButton.widthAnchor.constraint(greaterThanOrEqualToConstant: 74),

            viewerInspectorButton.centerYAnchor.constraint(equalTo: zoomButton.centerYAnchor),
            viewerInspectorButton.trailingAnchor.constraint(equalTo: workspaceView.trailingAnchor, constant: -10),
            viewerInspectorButton.widthAnchor.constraint(equalToConstant: 26),
            viewerInspectorButton.heightAnchor.constraint(equalToConstant: 24),

            hybridModeContainer.centerYAnchor.constraint(equalTo: zoomButton.centerYAnchor),
            hybridModeContainer.leadingAnchor.constraint(equalTo: zoomButton.trailingAnchor, constant: 8),
            hybridModeContainer.heightAnchor.constraint(equalToConstant: 24),
            hybridR1Btn.heightAnchor.constraint(equalToConstant: 20),
            hybridR2Btn.heightAnchor.constraint(equalToConstant: 20),
            hybridBothBtn.heightAnchor.constraint(equalToConstant: 20),

            transportBar.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            transportBar.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            transportBar.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            transportBar.heightAnchor.constraint(equalToConstant: 44)
        ])

        setupControllerBindings()
        setupLUTBindings()
        NotificationCenter.default.addObserver(
            forName: NSNotification.Name("MediaItemProxyGenerated"),
            object: nil,
            queue: .main
        ) { [weak self] _ in
            DispatchQueue.main.async {
                self?.updateProxyUI()
            }
        }

        self.view = root
    }

    public override func viewDidLayout() {
        super.viewDidLayout()
        applyZoomHostLayout()
    }

    // MARK: - Viewer Zoom & Pan Controls

    public func setViewerZoomFit() {
        isZoomFitMode = true
        zoomScale = 1.0
        zoomPanOffset = .zero
        interactionOverlay.isPanEnabled = false
        updateZoomButtonTitle()
        applyZoomHostLayout()
    }

    public func setViewerZoom(scale: CGFloat) {
        let clamped = max(0.5, min(6.0, scale))
        isZoomFitMode = false
        zoomScale = clamped
        interactionOverlay.isPanEnabled = true
        updateZoomButtonTitle()
        applyZoomHostLayout()
    }

    private func handleScrollZoom(deltaY: CGFloat, anchorPoint: CGPoint, isPrecise: Bool) {
        guard abs(deltaY) > 0.001 else { return }
        let oldScale = isZoomFitMode ? 1.0 : zoomScale
        let factor = isPrecise ? exp(deltaY * 0.009) : exp(deltaY * 0.08)
        let newScale = max(0.5, min(6.0, oldScale * factor))

        let wsSize = workspaceView.bounds.size
        if wsSize.width > 0, wsSize.height > 0, oldScale > 0 {
            let ratio = newScale / oldScale
            let dx = anchorPoint.x - wsSize.width * 0.5 - zoomPanOffset.x
            let dy = anchorPoint.y - wsSize.height * 0.5 - zoomPanOffset.y
            zoomPanOffset.x += dx * (1.0 - ratio)
            zoomPanOffset.y += dy * (1.0 - ratio)
        }

        isZoomFitMode = false
        zoomScale = newScale
        interactionOverlay.isPanEnabled = true
        updateZoomButtonTitle()
        applyZoomHostLayout()
    }

    private func handlePanDelta(dx: CGFloat, dy: CGFloat) {
        guard !isZoomFitMode else { return }
        zoomPanOffset.x += dx
        zoomPanOffset.y += dy
        applyZoomHostLayout()
    }

    private func updateZoomButtonTitle() {
        if isZoomFitMode {
            zoomButton.title = "Adatta ▾"
            zoomButton.isAccentActive = false
        } else {
            let pct = Int((zoomScale * 100.0).rounded())
            zoomButton.title = "\(pct)% ▾"
            zoomButton.isAccentActive = (abs(zoomScale - 1.0) > 0.01)
        }
    }

    private func applyZoomHostLayout() {
        let wsSize = workspaceView.bounds.size
        guard wsSize.width > 0, wsSize.height > 0 else { return }

        let availW = max(1.0, wsSize.width - 28.0)
        let availH = max(1.0, wsSize.height - 28.0)
        let ratio = max(0.1, currentAspectRatio)
        let fitW: CGFloat
        let fitH: CGFloat
        if (availW / availH) > ratio {
            fitH = availH
            fitW = fitH * ratio
        } else {
            fitW = availW
            fitH = fitW / ratio
        }

        let s = isZoomFitMode ? 1.0 : zoomScale
        let w = fitW * s
        let h = fitH * s

        if isZoomFitMode {
            zoomPanOffset = .zero
        } else {
            let maxPanX = abs(w - wsSize.width) * 0.5
            let maxPanY = abs(h - wsSize.height) * 0.5
            zoomPanOffset.x = max(-maxPanX, min(maxPanX, zoomPanOffset.x))
            zoomPanOffset.y = max(-maxPanY, min(maxPanY, zoomPanOffset.y))
        }

        let x = (wsSize.width - w) * 0.5 + zoomPanOffset.x
        let y = (wsSize.height - h) * 0.5 + zoomPanOffset.y
        videoFrameBox.frame = CGRect(x: x, y: y, width: w, height: h)
        videoFrameBox.layoutSubtreeIfNeeded()
        updateDualOverlaysLayout()
    }

    @objc private func onZoomDropdownClicked() {
        let presets: [(title: String, scale: CGFloat)] = [
            ("50%", 0.5),
            ("100%", 1.0),
            ("150%", 1.5),
            ("200%", 2.0),
            ("300%", 3.0),
            ("400%", 4.0)
        ]

        var items: [VisionMenuItem] = [
            .action(
                title: "Adatta",
                icon: .maximize2,
                isSelected: isZoomFitMode
            ) { [weak self] in
                self?.setViewerZoomFit()
            },
            .separator
        ]

        for preset in presets {
            let isSelected = !isZoomFitMode && abs(zoomScale - preset.scale) < 0.03
            items.append(.action(
                title: preset.title,
                isSelected: isSelected
            ) { [weak self] in
                self?.setViewerZoom(scale: preset.scale)
            })
        }

        let menu = VisionMenu(items: items)
        self.zoomMenu = menu
        menu.show(below: zoomButton, minWidth: 135)
    }

    private func setupTransportBar(_ bar: NSView) {
        let leftStack = NSStackView()
        leftStack.translatesAutoresizingMaskIntoConstraints = false
        leftStack.orientation = .horizontal
        leftStack.spacing = 8
        leftStack.alignment = .centerY
        bar.addSubview(leftStack)

        let centerStack = NSStackView()
        centerStack.translatesAutoresizingMaskIntoConstraints = false
        centerStack.orientation = .horizontal
        centerStack.spacing = 10
        centerStack.alignment = .centerY
        bar.addSubview(centerStack)

        let rightStack = NSStackView()
        rightStack.translatesAutoresizingMaskIntoConstraints = false
        rightStack.orientation = .horizontal
        rightStack.spacing = 8
        rightStack.alignment = .centerY
        bar.addSubview(rightStack)

        leftStack.spacing = 4
        centerStack.spacing = 10
        rightStack.spacing = 12

        NSLayoutConstraint.activate([
            leftStack.leadingAnchor.constraint(equalTo: bar.leadingAnchor, constant: 14),
            leftStack.centerYAnchor.constraint(equalTo: bar.centerYAnchor),
            leftStack.trailingAnchor.constraint(lessThanOrEqualTo: centerStack.leadingAnchor, constant: -12),

            centerStack.centerXAnchor.constraint(equalTo: bar.centerXAnchor),
            centerStack.centerYAnchor.constraint(equalTo: bar.centerYAnchor),

            rightStack.trailingAnchor.constraint(equalTo: bar.trailingAnchor, constant: -14),
            rightStack.centerYAnchor.constraint(equalTo: bar.centerYAnchor),
            rightStack.leadingAnchor.constraint(greaterThanOrEqualTo: centerStack.trailingAnchor, constant: 12)
        ])

        // Left Controls: Timecode & Duration
        timecodeLabel.font = NSFont.monospacedDigitSystemFont(ofSize: 13, weight: .bold)
        leftStack.addArrangedSubview(timecodeLabel)

        durationLabel.font = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .regular)
        durationLabel.textColor = .secondaryLabelColor
        leftStack.addArrangedSubview(durationLabel)

        // Center Controls: Step Back, Play/Pause, Step Forward
        stepBackButton.image = Lucide.template(.stepBack, size: 16)
        stepBackButton.activeTintColor = .white
        stepBackButton.target = self
        stepBackButton.action = #selector(onStepBackClicked)
        stepBackButton.widthAnchor.constraint(equalToConstant: 24).isActive = true
        stepBackButton.heightAnchor.constraint(equalToConstant: 24).isActive = true
        centerStack.addArrangedSubview(stepBackButton)

        playPauseButton.image = Lucide.template(.play, size: 18)
        playPauseButton.activeTintColor = .white
        playPauseButton.target = self
        playPauseButton.action = #selector(onPlayPauseClicked)
        playPauseButton.widthAnchor.constraint(equalToConstant: 26).isActive = true
        playPauseButton.heightAnchor.constraint(equalToConstant: 26).isActive = true
        centerStack.addArrangedSubview(playPauseButton)

        stepForwardButton.image = Lucide.template(.stepForward, size: 16)
        stepForwardButton.activeTintColor = .white
        stepForwardButton.target = self
        stepForwardButton.action = #selector(onStepForwardClicked)
        stepForwardButton.widthAnchor.constraint(equalToConstant: 24).isActive = true
        stepForwardButton.heightAnchor.constraint(equalToConstant: 24).isActive = true
        centerStack.addArrangedSubview(stepForwardButton)

        // Right Controls: LUT (Palette), Proxy (Feather), Full Screen (Maximize-2)
        lutToggleButton.image = Lucide.template(.palette, size: 17)
        lutToggleButton.activeTintColor = .systemCyan
        lutToggleButton.target = self
        lutToggleButton.action = #selector(onLUTToggleClicked)
        lutToggleButton.onLongPress = { [weak self] in
            self?.presentLUTSelectorModal()
        }
        lutToggleButton.widthAnchor.constraint(equalToConstant: 24).isActive = true
        lutToggleButton.heightAnchor.constraint(equalToConstant: 24).isActive = true
        rightStack.addArrangedSubview(lutToggleButton)
        updateLUTButtonState()

        proxyToggleButton.image = Lucide.template(.feather, size: 17)
        proxyToggleButton.activeTintColor = .systemGreen
        proxyToggleButton.target = self
        proxyToggleButton.action = #selector(onProxyToggleClicked)
        proxyToggleButton.widthAnchor.constraint(equalToConstant: 24).isActive = true
        proxyToggleButton.heightAnchor.constraint(equalToConstant: 24).isActive = true
        rightStack.addArrangedSubview(proxyToggleButton)
        updateProxyUI()

        fullScreenButton.image = Lucide.template(.maximize2, size: 16)
        fullScreenButton.activeTintColor = .white
        fullScreenButton.target = self
        fullScreenButton.action = #selector(toggleFullScreen)
        fullScreenButton.widthAnchor.constraint(equalToConstant: 24).isActive = true
        fullScreenButton.heightAnchor.constraint(equalToConstant: 24).isActive = true
        rightStack.addArrangedSubview(fullScreenButton)
    }

    private func setupControllerBindings() {
        playbackController.addTimeObserver(self) { [weak self] _ in
            guard let self = self else { return }
            let formatted = self.playbackController.formattedCurrentTime
            if self.timecodeLabel.stringValue != formatted {
                self.timecodeLabel.stringValue = formatted
            }
        }

        playbackController.addPlayStateObserver(self) { [weak self] isPlaying in
            let icon: LucideIcon = isPlaying ? .pause : .play
            self?.playPauseButton.image = Lucide.template(icon, size: 18)
            self?.updatePlaybackSpeedBadge()
        }

        playbackController.addPlaybackRateObserver(self) { [weak self] _ in
            self?.updatePlaybackSpeedBadge()
        }

        let icon: LucideIcon = playbackController.isPlaying ? .pause : .play
        playPauseButton.image = Lucide.template(icon, size: 18)
        updatePlaybackSpeedBadge()

        playbackController.addWillReplaceItemObserver(self) { [weak self] cgImage in
            guard let self = self else { return }
            if let cg = cgImage {
                self.freezeFrameOverlay.layer?.contents = cg
                self.freezeFrameOverlay.isHidden = false
            } else {
                // Keep previous held frame if already showing; otherwise hold black until seek finishes so frame 0 never flashes
                self.freezeFrameOverlay.isHidden = false
            }
        }
        playbackController.addReadyFrameObserver(self) { [weak self] in
            self?.freezeFrameOverlay.isHidden = true
            self?.freezeFrameOverlay.layer?.contents = nil
        }
    }

    private func setupLUTBindings() {
        updateLUTFilter()
        updateLUTButtonState()
        NotificationCenter.default.addObserver(
            forName: LUTEngine.stateChangedNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.updateLUTFilter()
            self?.updateLUTButtonState()
        }
        NotificationCenter.default.addObserver(
            forName: VectorscopeEngine.visibilityChangedNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.updateLUTFilter()
        }
    }

    private func updateLUTButtonState() {
        lutToggleButton.isToggleActive = LUTEngine.shared.isColorGradeEnabled
    }

    public func setInspectorToggleActive(_ active: Bool) {
        viewerInspectorButton.isToggleActive = active
    }

    @objc private func onViewerInspectorBtnClicked() {
        onInspectorToggleClicked?()
    }

    private func applyLUTToPlayerItemIfNeeded(_ playerItem: AVPlayerItem, hasVideo: Bool) {
        let lutParams = LUTEngine.shared.currentLUTParameters()
        guard hasVideo, (lutParams != nil || VectorscopeEngine.shared.isVisible) else {
            playerItem.videoComposition = nil
            return
        }
        let vComp = AVVideoComposition(asset: playerItem.asset) { request in
            let src = request.sourceImage
            let out: CIImage
            if let params = lutParams {
                out = LUTEngine.apply(params, to: src.clampedToExtent()).cropped(to: src.extent)
            } else {
                out = src
            }
            if VectorscopeEngine.shared.isVisible {
                VectorscopeEngine.shared.submitFrame(ciImage: out, extent: src.extent)
            }
            request.finish(with: out, context: LUTEngine.unColorManagedCIContext)
        }
        playerItem.videoComposition = vComp
    }

    private func applyLUTToCGImageIfNeeded(_ cgImage: CGImage) -> CGImage {
        guard let lutParams = LUTEngine.shared.currentLUTParameters() else { return cgImage }
        let ci = LUTEngine.makeUnColorManagedImage(cgImage: cgImage)
        let filtered = LUTEngine.apply(lutParams, to: ci.clampedToExtent()).cropped(to: ci.extent)
        return LUTEngine.unColorManagedCIContext.createCGImage(filtered, from: ci.extent, format: .RGBA8, colorSpace: LUTEngine.displayOutputColorSpace) ?? cgImage
    }

    private func updateLUTFilter() {
        // Timeline rendering executes cleanly in CompositionEngine GPU VisionLUTCompositor (never layer?.filters on AVPlayerView).
        if !(playerView.layer?.filters?.isEmpty ?? true) {
            playerView.layer?.filters = []
        }
        if !(freezeFrameOverlay.layer?.filters?.isEmpty ?? true) {
            freezeFrameOverlay.layer?.filters = []
        }
        if isSourcePreviewActive, sourcePreviewTimelineId == nil, let srcItem = sourcePlayer?.currentItem {
            applyLUTToPlayerItemIfNeeded(srcItem, hasVideo: !sourcePlayerView.isHidden)
        }
        if isAlbumPreviewActive {
            showAlbumFrame(block: currentAlbumBlock, totalCount: currentAlbumTotalCount)
        }
    }

    @objc private func onLUTToggleClicked() {
        LUTEngine.shared.isColorGradeEnabled.toggle()
        updateLUTButtonState()
        updateLUTFilter()
        DebugLogger.shared.log(
            "Color Grade (oltre LUT di base): \(LUTEngine.shared.isColorGradeEnabled ? "ATTIVA" : "BYPASS")",
            level: .info
        )
    }

    private func presentLUTSelectorModal() {
        if let existing = lutPopover, existing.isShown {
            existing.performClose(nil)
            return
        }
        let vc = LUTSelectorPopoverController(
            onPresetSelected: { [weak self] preset in
                if preset == .custom {
                    self?.lutPopover?.performClose(nil)
                    self?.chooseCustomCubeFile()
                } else {
                    LUTEngine.shared.currentPreset = preset
                    LUTEngine.shared.isEnabled = true
                    self?.updateLUTButtonState()
                    self?.updateLUTFilter()
                    DebugLogger.shared.log("Preset LUT impostato: \(preset.rawValue)", level: .info)
                }
            },
            onToggleEnabled: { [weak self] enabled in
                LUTEngine.shared.isEnabled = enabled
                self?.updateLUTButtonState()
                self?.updateLUTFilter()
            }
        )
        let popover = NSPopover()
        popover.behavior = .transient
        popover.appearance = NSAppearance(named: .darkAqua)
        popover.contentViewController = vc
        popover.contentSize = NSSize(width: 300, height: 155)
        popover.show(relativeTo: lutToggleButton.bounds, of: lutToggleButton, preferredEdge: .maxY)
        self.lutPopover = popover
    }

    private func chooseCustomCubeFile() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = []
        panel.allowsOtherFileTypes = true
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.message = "Seleziona un file LUT .cube 3D"
        if panel.runModal() == .OK, let url = panel.url {
            if LUTEngine.shared.loadCustomCubeFile(from: url) {
                LUTEngine.shared.isEnabled = true
                updateLUTButtonState()
                updateLUTFilter()
                DebugLogger.shared.log("LUT .cube caricato con successo: '\(url.lastPathComponent)'", level: .info)
            } else {
                DebugLogger.shared.log("Impossibile caricare LUT .cube: formato non valido.", level: .error)
            }
        }
    }

    @objc public func toggleFullScreen() {
        if let fs = fullScreenController, fs.window?.isVisible == true {
            fs.closeFullScreen()
            fullScreenController = nil
        } else {
            let fs = FullScreenPlayerWindowController(playbackController: playbackController)
            fs.showWindow(nil)
            self.fullScreenController = fs
            DebugLogger.shared.log("Viewer a schermo intero attivato (Control + F)", level: .info)
        }
    }

    public func setAspectRatio(width: CGFloat, height: CGFloat) {
        guard height > 0 else { return }
        let newRatio = width / height
        self.currentAspectRatio = newRatio
        applyZoomHostLayout()
        DebugLogger.shared.log("Aspect ratio riquadro aggiornato a: \(Int(width))x\(Int(height)) (ratio: \(String(format: "%.2f", newRatio)))", level: .info)
    }

    public func updateAspectRatio(formatSize: CGSize) {
        setAspectRatio(width: formatSize.width, height: formatSize.height)
    }

    // MARK: - Hybrid Dual-Resolution Viewer

    public func configureHybridMode(
        isHybrid: Bool,
        primaryFormat: TimelineFormat,
        secondaryFormat: TimelineFormat,
        viewerMode: HybridViewerMode,
        activeEditingSlot: TimelineResolutionSlot
    ) {
        self.isHybridMode = isHybrid
        self.hybridPrimaryFormat = primaryFormat
        self.hybridSecondaryFormat = secondaryFormat
        self.hybridViewerMode = isHybrid ? viewerMode : .primary
        self.hybridActiveEditingSlot = isHybrid ? activeEditingSlot : .primary

        if isHybrid && self.hybridViewerMode == .both {
            self.dualLayout = DualViewportLayout.compute(
                primarySize: primaryFormat.size,
                secondarySize: secondaryFormat.size
            )
            setAspectRatio(width: dualLayout!.canvasSize.width, height: dualLayout!.canvasSize.height)
        } else if isHybrid && self.hybridViewerMode == .secondary {
            self.dualLayout = nil
            setAspectRatio(width: secondaryFormat.size.width, height: secondaryFormat.size.height)
        } else {
            self.dualLayout = nil
            setAspectRatio(width: primaryFormat.size.width, height: primaryFormat.size.height)
        }

        updateHybridButtonTitles()
        updateHybridControlsVisibility()
        applyZoomHostLayout()
    }

    private func updateHybridButtonTitles() {
        let pSize = hybridPrimaryFormat.size
        let sSize = hybridSecondaryFormat.size
        hybridR1Btn.title = "R1 \(shortAspectLabel(for: pSize))"
        hybridR2Btn.title = "R2 \(shortAspectLabel(for: sSize))"
        hybridBothBtn.title = "Entrambi"

        hybridR1Btn.isAccentActive = (hybridViewerMode == .primary)
        hybridR2Btn.isAccentActive = (hybridViewerMode == .secondary)
        hybridBothBtn.isAccentActive = (hybridViewerMode == .both)

        let pTag = "R1 \(Int(pSize.width))×\(Int(pSize.height))"
        let sTag = "R2 \(Int(sSize.width))×\(Int(sSize.height))"
        let r1Active = (hybridActiveEditingSlot == .primary)
        dualR1Badge.stringValue = r1Active ? "● \(pTag)" : "  \(pTag)"
        dualR2Badge.stringValue = r1Active ? "  \(sTag)" : "● \(sTag)"
        dualR1Badge.textColor = r1Active ? .systemCyan : NSColor(calibratedWhite: 0.78, alpha: 0.92)
        dualR2Badge.textColor = r1Active ? NSColor(calibratedWhite: 0.78, alpha: 0.92) : .systemCyan

        dualR1Overlay.layer?.borderColor = (r1Active ? NSColor.systemCyan : NSColor(calibratedWhite: 0.45, alpha: 0.55)).cgColor
        dualR1Overlay.layer?.borderWidth = r1Active ? 2.0 : 1.0
        dualR2Overlay.layer?.borderColor = (r1Active ? NSColor(calibratedWhite: 0.45, alpha: 0.55) : NSColor.systemCyan).cgColor
        dualR2Overlay.layer?.borderWidth = r1Active ? 1.0 : 2.0
    }

    private func shortAspectLabel(for size: CGSize) -> String {
        guard size.width > 0, size.height > 0 else { return "" }
        let ratio = size.width / size.height
        if abs(ratio - 16.0 / 9.0) < 0.05 { return "16:9" }
        if abs(ratio - 9.0 / 16.0) < 0.05 { return "9:16" }
        if abs(ratio - 1.0) < 0.05 { return "1:1" }
        if abs(ratio - 3.0 / 2.0) < 0.05 { return "3:2" }
        if abs(ratio - 4.0 / 5.0) < 0.05 { return "4:5" }
        return "\(Int(size.width))×\(Int(size.height))"
    }

    private func updateHybridControlsVisibility() {
        let showBar = isHybridMode && !isSourcePreviewActive && !isAlbumPreviewActive
        hybridModeContainer.isHidden = !showBar
        let showDual = showBar && (hybridViewerMode == .both)
        dualR1Overlay.isHidden = !showDual
        dualR2Overlay.isHidden = !showDual
        if showDual {
            updateDualOverlaysLayout()
        }
    }

    private func updateDualOverlaysLayout() {
        guard isHybridMode, hybridViewerMode == .both, !isSourcePreviewActive, !isAlbumPreviewActive else {
            dualR1Overlay.isHidden = true
            dualR2Overlay.isHidden = true
            return
        }
        let layout = dualLayout ?? DualViewportLayout.compute(
            primarySize: hybridPrimaryFormat.size,
            secondarySize: hybridSecondaryFormat.size
        )
        let bw = videoFrameBox.bounds.width
        let bh = videoFrameBox.bounds.height
        guard bw > 1, bh > 1 else { return }

        let pn = layout.primaryNormalizedRect
        let sn = layout.secondaryNormalizedRect
        dualR1Overlay.frame = CGRect(x: pn.minX * bw, y: pn.minY * bh, width: pn.width * bw, height: pn.height * bh)
        dualR2Overlay.frame = CGRect(x: sn.minX * bw, y: sn.minY * bh, width: sn.width * bw, height: sn.height * bh)
        dualR1Overlay.isHidden = false
        dualR2Overlay.isHidden = false
    }

    private func handleDualViewerSingleClick(at pointInWorkspace: CGPoint) {
        guard isHybridMode, hybridViewerMode == .both, !isSourcePreviewActive, !isAlbumPreviewActive else { return }
        let ptInBox = videoFrameBox.convert(pointInWorkspace, from: workspaceView)
        let selectedSlot: TimelineResolutionSlot?
        if dualR1Overlay.frame.contains(ptInBox) {
            selectedSlot = .primary
        } else if dualR2Overlay.frame.contains(ptInBox) {
            selectedSlot = .secondary
        } else {
            selectedSlot = nil
        }
        if let slot = selectedSlot, slot != hybridActiveEditingSlot {
            hybridActiveEditingSlot = slot
            updateHybridButtonTitles()
            onHybridEditingSlotSelected?(slot)
        }
    }

    @objc private func onHybridR1Clicked() {
        guard hybridViewerMode != .primary else { return }
        onHybridViewerModeSelected?(.primary)
    }

    @objc private func onHybridR2Clicked() {
        guard hybridViewerMode != .secondary else { return }
        onHybridViewerModeSelected?(.secondary)
    }

    @objc private func onHybridBothClicked() {
        guard hybridViewerMode != .both else { return }
        onHybridViewerModeSelected?(.both)
    }

    public func updateTimeDisplay() {
        guard !isAlbumPreviewActive else { return }
        timecodeLabel.stringValue = playbackController.formattedCurrentTime
        durationLabel.stringValue = "/ \(playbackController.formattedDuration)"
    }

    @objc private func onPlayPauseClicked() {
        guard !isAlbumPreviewActive else { return }
        if isSourcePreviewActive {
            toggleSourcePlayPause()
            return
        }
        playbackController.togglePlayPause()
    }

    @objc private func onStepBackClicked() {
        guard !isAlbumPreviewActive else { return }
        if isSourcePreviewActive {
            stepSourcePreview(byFrames: -1)
            return
        }
        playbackController.step(by: -1)
    }

    @objc private func onStepForwardClicked() {
        guard !isAlbumPreviewActive else { return }
        if isSourcePreviewActive {
            stepSourcePreview(byFrames: 1)
            return
        }
        playbackController.step(by: 1)
    }

    private func stepSourcePreview(byFrames delta: Int) {
        guard isSourcePreviewActive, let player = sourcePlayer else { return }
        player.pause()
        sourcePlaybackRate = 1.0
        setSourcePlayingState(false)
        let curSec = CMTimeGetSeconds(player.currentTime())
        let stepSec = Double(delta) / 25.0
        let nextSec = max(0.0, min(sourceDurationSeconds, (curSec.isFinite ? curSec : 0.0) + stepSec))
        let target = CMTime(seconds: nextSec, preferredTimescale: 600)
        player.seek(to: target, toleranceBefore: .zero, toleranceAfter: .zero)
        sourceScrubBar.updateCurrentTime(nextSec)
        sourceAudioWaveformView.updateCurrentTime(nextSec)
        updatePlaybackSpeedBadge()
    }

    public func showAlbumFrame(block: TimelineModel.AlbumFrameBlock?, totalCount: Int) {
        albumRenderTask?.cancel()
        albumRenderTask = nil
        if isSourcePreviewActive {
            hideSourcePreview()
        }

        isAlbumPreviewActive = true
        currentAlbumBlock = block
        currentAlbumTotalCount = totalCount

        playPauseButton.isEnabled = false
        playPauseButton.alphaValue = 0.3
        stepBackButton.isEnabled = false
        stepBackButton.alphaValue = 0.3
        stepForwardButton.isEnabled = false
        stepForwardButton.alphaValue = 0.3

        albumFrameOverlay.isHidden = false
        updateProxyUI()
        updateHybridControlsVisibility()

        guard let block = block else {
            albumFrameOverlay.image = nil
            albumEmptyLabel.isHidden = false
            albumBadgeLabel.isHidden = true
            timecodeLabel.stringValue = "ALBUM 0/0"
            durationLabel.stringValue = "Nessun marcatore M"
            return
        }

        albumEmptyLabel.isHidden = true
        timecodeLabel.stringValue = "#\(block.index + 1) / \(max(1, totalCount))"
        durationLabel.stringValue = block.clip.mediaItem.name

        // Risolvi prima URL originale alla massima risoluzione (non proxy)
        let originalURL = block.clip.mediaItem.url
        let targetURL = FileManager.default.fileExists(atPath: originalURL.path) ? originalURL : block.clip.mediaItem.effectiveURL
        let seekSec = max(0.0, block.markerSourceSeconds)
        let lutParams = LUTEngine.shared.currentLUTParameters()
        let colorGrade = block.clip.colorGrade
        let ciContext = LUTEngine.unColorManagedCIContext
        let colorSpace = LUTEngine.displayOutputColorSpace

        albumRenderTask = Task.detached(priority: .userInitiated) { [weak self] in
            let asset = AVURLAsset(url: targetURL)
            let gen = AVAssetImageGenerator(asset: asset)
            gen.maximumSize = .zero
            gen.appliesPreferredTrackTransform = true
            gen.requestedTimeToleranceBefore = .zero
            gen.requestedTimeToleranceAfter = .zero

            let cmTime = CMTime(seconds: seekSec, preferredTimescale: 600)
            var rawCG: CGImage?
            if let cg = try? gen.copyCGImage(at: cmTime, actualTime: nil) {
                rawCG = cg
            } else {
                gen.requestedTimeToleranceBefore = .positiveInfinity
                gen.requestedTimeToleranceAfter = .positiveInfinity
                rawCG = try? gen.copyCGImage(at: cmTime, actualTime: nil)
            }

            if Task.isCancelled { return }

            let resolvedCG: CGImage? = {
                guard let cg = rawCG else { return nil }
                let ciInput = LUTEngine.makeUnColorManagedImage(cgImage: cg)
                if lutParams != nil || !colorGrade.isIdentity {
                    let ciFiltered = LUTEngine.applyGradeAndLUT(colorGrade, lut: lutParams, to: ciInput.clampedToExtent()).cropped(to: ciInput.extent)
                    if VectorscopeEngine.shared.isVisible {
                        VectorscopeEngine.shared.submitFrame(ciImage: ciFiltered, extent: ciInput.extent, force: true)
                    }
                    return ciContext.createCGImage(
                        ciFiltered,
                        from: ciInput.extent,
                        format: .RGBA8,
                        colorSpace: colorSpace
                    ) ?? cg
                } else {
                    if VectorscopeEngine.shared.isVisible {
                        VectorscopeEngine.shared.submitFrame(ciImage: ciInput, extent: ciInput.extent, force: true)
                    }
                    return cg
                }
            }()

            await MainActor.run { [weak self] in
                guard let self = self, !Task.isCancelled, self.isAlbumPreviewActive, self.currentAlbumBlock?.id == block.id else { return }
                guard let cg = resolvedCG else {
                    self.albumBadgeLabel.stringValue = " 📷 Errore frame "
                    self.albumBadgeLabel.isHidden = false
                    return
                }
                let size = NSSize(width: cg.width, height: cg.height)
                self.albumFrameOverlay.image = NSImage(cgImage: cg, size: size)
                self.updateAspectRatio(formatSize: CGSize(width: cg.width, height: cg.height))
                self.setViewerZoomFit()
                self.albumBadgeLabel.stringValue = " 📷 \(cg.width)×\(cg.height) • #\(block.index + 1)/\(max(1, totalCount)) "
                self.albumBadgeLabel.isHidden = false
                self.durationLabel.stringValue = "\(cg.width)×\(cg.height) • \(block.clip.mediaItem.name)"
            }
        }
    }

    public func hideAlbumFrame(timelineFormatSize: CGSize?) {
        albumRenderTask?.cancel()
        albumRenderTask = nil
        isAlbumPreviewActive = false
        currentAlbumBlock = nil
        currentAlbumTotalCount = 0

        albumFrameOverlay.isHidden = true
        albumFrameOverlay.image = nil
        albumEmptyLabel.isHidden = true
        albumBadgeLabel.isHidden = true

        playPauseButton.isEnabled = true
        playPauseButton.alphaValue = 1.0
        stepBackButton.isEnabled = true
        stepBackButton.alphaValue = 1.0
        stepForwardButton.isEnabled = true
        stepForwardButton.alphaValue = 1.0

        updateProxyUI()
        updateHybridControlsVisibility()
        if let size = timelineFormatSize {
            updateAspectRatio(formatSize: size)
            setViewerZoomFit()
        }
        updateTimeDisplay()
    }

    public func updateProxyUI() {
        let hasAnyProxy = hasAnyProxyProvider?() ?? false
        proxyToggleButton.isHidden = !hasAnyProxy
        let isEnabled = hasAnyProxy && EditorProject.shared.isProxyPlaybackEnabled
        proxyToggleButton.isToggleActive = EditorProject.shared.isProxyPlaybackEnabled
        proxyBadgeLabel.isHidden = !isEnabled || isSourcePreviewActive || isAlbumPreviewActive
    }

    private func setupSlipPreviewOverlay() {
        slipPreviewContainer.translatesAutoresizingMaskIntoConstraints = false
        slipPreviewContainer.wantsLayer = true
        slipPreviewContainer.layer?.backgroundColor = NSColor(calibratedWhite: 0.04, alpha: 0.98).cgColor
        slipPreviewContainer.setContentCompressionResistancePriority(.init(1), for: .horizontal)
        slipPreviewContainer.setContentCompressionResistancePriority(.init(1), for: .vertical)
        slipPreviewContainer.isHidden = true

        slipHeaderLabel.translatesAutoresizingMaskIntoConstraints = false
        slipHeaderLabel.font = NSFont.monospacedDigitSystemFont(ofSize: 10.5, weight: .semibold)
        slipHeaderLabel.textColor = NSColor(calibratedWhite: 0.88, alpha: 1.0)
        slipHeaderLabel.alignment = .center
        slipHeaderLabel.lineBreakMode = .byTruncatingMiddle
        slipHeaderLabel.setContentCompressionResistancePriority(.init(1), for: .horizontal)

        func makeFramePanel(
            canvasView: NSView,
            badgeLabel: NSTextField,
            accentColor: NSColor
        ) -> NSView {
            let box = NSView()
            box.translatesAutoresizingMaskIntoConstraints = false
            box.wantsLayer = true
            box.layer?.backgroundColor = NSColor.black.cgColor
            box.layer?.cornerRadius = 4
            box.layer?.borderWidth = 1.2
            box.layer?.borderColor = accentColor.withAlphaComponent(0.75).cgColor
            box.layer?.masksToBounds = true
            box.setContentCompressionResistancePriority(.init(1), for: .horizontal)
            box.setContentCompressionResistancePriority(.init(1), for: .vertical)

            canvasView.translatesAutoresizingMaskIntoConstraints = false
            canvasView.wantsLayer = true
            canvasView.layer?.backgroundColor = NSColor.black.cgColor
            canvasView.layer?.contentsGravity = .resizeAspect
            canvasView.layer?.masksToBounds = true
            canvasView.setContentCompressionResistancePriority(.init(1), for: .horizontal)
            canvasView.setContentCompressionResistancePriority(.init(1), for: .vertical)
            box.addSubview(canvasView)

            let pill = NSView()
            pill.translatesAutoresizingMaskIntoConstraints = false
            pill.wantsLayer = true
            pill.layer?.backgroundColor = NSColor(calibratedWhite: 0.06, alpha: 0.86).cgColor
            pill.layer?.cornerRadius = 3
            pill.layer?.borderWidth = 0.8
            pill.layer?.borderColor = accentColor.withAlphaComponent(0.65).cgColor
            box.addSubview(pill)

            badgeLabel.translatesAutoresizingMaskIntoConstraints = false
            badgeLabel.font = NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .bold)
            badgeLabel.textColor = accentColor
            pill.addSubview(badgeLabel)

            NSLayoutConstraint.activate([
                canvasView.topAnchor.constraint(equalTo: box.topAnchor),
                canvasView.leadingAnchor.constraint(equalTo: box.leadingAnchor),
                canvasView.trailingAnchor.constraint(equalTo: box.trailingAnchor),
                canvasView.bottomAnchor.constraint(equalTo: box.bottomAnchor),

                pill.topAnchor.constraint(equalTo: box.topAnchor, constant: 6),
                pill.leadingAnchor.constraint(equalTo: box.leadingAnchor, constant: 6),
                badgeLabel.topAnchor.constraint(equalTo: pill.topAnchor, constant: 2),
                badgeLabel.bottomAnchor.constraint(equalTo: pill.bottomAnchor, constant: -2),
                badgeLabel.leadingAnchor.constraint(equalTo: pill.leadingAnchor, constant: 5),
                badgeLabel.trailingAnchor.constraint(equalTo: pill.trailingAnchor, constant: -5)
            ])
            return box
        }

        let inPanel = makeFramePanel(
            canvasView: slipInCanvasView,
            badgeLabel: slipInTimeLabel,
            accentColor: NSColor(calibratedRed: 0.25, green: 0.85, blue: 0.55, alpha: 1.0)
        )
        let outPanel = makeFramePanel(
            canvasView: slipOutCanvasView,
            badgeLabel: slipOutTimeLabel,
            accentColor: NSColor(calibratedRed: 1.0, green: 0.65, blue: 0.20, alpha: 1.0)
        )

        let stack = NSStackView(views: [inPanel, outPanel])
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.orientation = .horizontal
        stack.distribution = .fillEqually
        stack.spacing = 6
        stack.setContentCompressionResistancePriority(.init(1), for: .horizontal)
        stack.setContentCompressionResistancePriority(.init(1), for: .vertical)

        slipPreviewContainer.addSubview(slipHeaderLabel)
        slipPreviewContainer.addSubview(stack)

        NSLayoutConstraint.activate([
            slipHeaderLabel.topAnchor.constraint(equalTo: slipPreviewContainer.topAnchor, constant: 4),
            slipHeaderLabel.leadingAnchor.constraint(equalTo: slipPreviewContainer.leadingAnchor, constant: 8),
            slipHeaderLabel.trailingAnchor.constraint(equalTo: slipPreviewContainer.trailingAnchor, constant: -8),

            stack.topAnchor.constraint(equalTo: slipHeaderLabel.bottomAnchor, constant: 4),
            stack.leadingAnchor.constraint(equalTo: slipPreviewContainer.leadingAnchor, constant: 4),
            stack.trailingAnchor.constraint(equalTo: slipPreviewContainer.trailingAnchor, constant: -4),
            stack.bottomAnchor.constraint(equalTo: slipPreviewContainer.bottomAnchor, constant: -4)
        ])
    }

    private func formatSlipTimecode(_ seconds: Double, fps: Double) -> String {
        let safeSec = max(0.0, seconds)
        let safeFps = max(1.0, fps)
        let totalFrames = Int((safeSec * safeFps).rounded())
        let fpsInt = max(1, Int(safeFps.rounded()))
        let ff = totalFrames % fpsInt
        let totalSecs = totalFrames / fpsInt
        let ss = totalSecs % 60
        let mm = (totalSecs / 60) % 60
        let hh = totalSecs / 3600
        if hh > 0 {
            return String(format: "%02d:%02d:%02d:%02d", hh, mm, ss, ff)
        }
        return String(format: "%02d:%02d:%02d", mm, ss, ff)
    }

    public func showSlipDualPreview(url: URL, inSeconds: Double, outSeconds: Double, fps: Double, clipName: String) {
        if isSourcePreviewActive {
            hideSourcePreview()
        }
        let wasHidden = slipPreviewContainer.isHidden
        let urlChanged = slipGeneratorURL != url
        if urlChanged || wasHidden {
            slipGenerator?.cancelAllCGImageGeneration()
            isSlipDecodeInFlight = false
            pendingSlipRequest = nil
            if urlChanged {
                let asset = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
                let gen = AVAssetImageGenerator(asset: asset)
                gen.appliesPreferredTrackTransform = true
                gen.maximumSize = CGSize(width: 960, height: 540)
                let tol = CMTime(seconds: 0.04, preferredTimescale: 600)
                gen.requestedTimeToleranceBefore = tol
                gen.requestedTimeToleranceAfter = tol
                slipGenerator = gen
                slipGeneratorURL = url
                slipInCanvasView.layer?.contents = nil
                slipOutCanvasView.layer?.contents = nil
            }
        }

        slipPreviewContainer.isHidden = false
        let inTC = formatSlipTimecode(inSeconds, fps: fps)
        let outTC = formatSlipTimecode(outSeconds, fps: fps)
        slipHeaderLabel.stringValue = "SLIP — \(clipName)"
        slipInTimeLabel.stringValue = "IN \(inTC)"
        slipOutTimeLabel.stringValue = "OUT \(outTC)"

        if isSlipDecodeInFlight {
            pendingSlipRequest = (url: url, inSec: inSeconds, outSec: outSeconds, fps: fps)
            return
        }
        startSlipDecode(url: url, inSeconds: inSeconds, outSeconds: outSeconds, fps: fps)
    }

    private func startSlipDecode(url: URL, inSeconds: Double, outSeconds: Double, fps: Double) {
        guard let gen = slipGenerator, slipGeneratorURL == url, !slipPreviewContainer.isHidden else { return }
        isSlipDecodeInFlight = true
        slipRequestToken &+= 1
        let token = slipRequestToken

        let frameStep = 0.5 / max(1.0, fps)
        let reqInSec = max(0.0, inSeconds)
        let reqOutSec = max(reqInSec, outSeconds - frameStep)
        let inCM = CMTime(seconds: reqInSec, preferredTimescale: 600)
        let outCM = CMTime(seconds: reqOutSec, preferredTimescale: 600)

        var remaining = 2
        gen.generateCGImagesAsynchronously(forTimes: [NSValue(time: inCM), NSValue(time: outCM)]) { [weak self] requestedTime, cgImage, _, result, _ in
            let processedCG: CGImage? = (result == .succeeded) ? cgImage.map { self?.applyLUTToCGImageIfNeeded($0) ?? $0 } : nil
            let isStart = abs(CMTimeGetSeconds(requestedTime) - reqInSec) <= abs(CMTimeGetSeconds(requestedTime) - reqOutSec)
            DispatchQueue.main.async {
                guard let self = self else { return }
                if self.slipRequestToken == token, !self.slipPreviewContainer.isHidden, let cg = processedCG {
                    if isStart {
                        self.slipInCanvasView.layer?.contents = cg
                    } else {
                        self.slipOutCanvasView.layer?.contents = cg
                    }
                }
                remaining -= 1
                if remaining <= 0, self.slipRequestToken == token {
                    self.isSlipDecodeInFlight = false
                    if let next = self.pendingSlipRequest {
                        self.pendingSlipRequest = nil
                        if !self.slipPreviewContainer.isHidden {
                            self.startSlipDecode(url: next.url, inSeconds: next.inSec, outSeconds: next.outSec, fps: next.fps)
                        }
                    }
                }
            }
        }
    }

    public func hideSlipDualPreview() {
        slipRequestToken &+= 1
        isSlipDecodeInFlight = false
        pendingSlipRequest = nil
        slipGenerator?.cancelAllCGImageGeneration()
        slipPreviewContainer.isHidden = true
    }

    @objc private func onProxyToggleClicked() {
        EditorProject.shared.isProxyPlaybackEnabled.toggle()
        updateProxyUI()
        DebugLogger.shared.log("Riproduzione Proxy: \(EditorProject.shared.isProxyPlaybackEnabled ? "ATTIVA ⚡ (File leggeri conformi)" : "DISATTIVA (File originali alta ris.)")", level: .info)
        onProxyToggled?()
    }

    // MARK: - Media Pool Source Clip Preview

    private func setupSourcePreviewOverlay() {
        sourcePreviewContainer.translatesAutoresizingMaskIntoConstraints = false
        sourcePreviewContainer.wantsLayer = true
        sourcePreviewContainer.layer?.backgroundColor = NSColor(calibratedWhite: 0.05, alpha: 1.0).cgColor
        sourcePreviewContainer.setContentCompressionResistancePriority(.init(1), for: .horizontal)
        sourcePreviewContainer.setContentCompressionResistancePriority(.init(1), for: .vertical)
        sourcePreviewContainer.isHidden = true

        sourcePlayerView.translatesAutoresizingMaskIntoConstraints = false
        sourcePlayerView.wantsLayer = true
        sourcePlayerView.controlsStyle = .none
        sourcePlayerView.showsFullScreenToggleButton = false
        sourcePlayerView.videoGravity = .resizeAspect
        if #available(macOS 13.0, *) {
            sourcePlayerView.allowsVideoFrameAnalysis = false
        }
        sourcePreviewContainer.addSubview(sourcePlayerView)

        sourceAudioPlaceholder.translatesAutoresizingMaskIntoConstraints = false
        sourceAudioPlaceholder.wantsLayer = true
        sourceAudioPlaceholder.layer?.backgroundColor = NSColor(calibratedWhite: 0.095, alpha: 0.96).cgColor
        sourceAudioPlaceholder.layer?.cornerRadius = 12
        sourceAudioPlaceholder.layer?.borderWidth = 1.0
        sourceAudioPlaceholder.layer?.borderColor = NSColor.systemGreen.withAlphaComponent(0.32).cgColor
        sourceAudioPlaceholder.isHidden = true
        sourcePreviewContainer.addSubview(sourceAudioPlaceholder)

        sourceAudioArtworkView.translatesAutoresizingMaskIntoConstraints = false
        sourceAudioArtworkView.wantsLayer = true
        sourceAudioArtworkView.layer?.backgroundColor = NSColor(calibratedWhite: 0.14, alpha: 1.0).cgColor
        sourceAudioArtworkView.layer?.cornerRadius = 10
        sourceAudioArtworkView.layer?.masksToBounds = true
        sourceAudioArtworkView.imageScaling = .scaleProportionallyUpOrDown
        sourceAudioPlaceholder.addSubview(sourceAudioArtworkView)

        sourceAudioTitleLabel.translatesAutoresizingMaskIntoConstraints = false
        sourceAudioTitleLabel.font = NSFont.systemFont(ofSize: 15, weight: .semibold)
        sourceAudioTitleLabel.textColor = .white
        sourceAudioTitleLabel.alignment = .center
        sourceAudioTitleLabel.lineBreakMode = .byTruncatingMiddle
        sourceAudioPlaceholder.addSubview(sourceAudioTitleLabel)

        sourceAudioSubtitleLabel.translatesAutoresizingMaskIntoConstraints = false
        sourceAudioSubtitleLabel.font = NSFont.monospacedDigitSystemFont(ofSize: 11.5, weight: .medium)
        sourceAudioSubtitleLabel.textColor = NSColor(calibratedWhite: 0.72, alpha: 1.0)
        sourceAudioSubtitleLabel.alignment = .center
        sourceAudioSubtitleLabel.lineBreakMode = .byTruncatingMiddle
        sourceAudioPlaceholder.addSubview(sourceAudioSubtitleLabel)

        sourceAudioWaveformView.translatesAutoresizingMaskIntoConstraints = false
        sourceAudioWaveformView.onScrubSeconds = { [weak self] sec, isStart in
            guard let self = self, let player = self.sourcePlayer else { return }
            if isStart {
                self.isScrubbingSourceBar = true
                player.pause()
                self.sourcePlaybackRate = 1.0
                self.setSourcePlayingState(false)
            }
            let target = CMTime(seconds: max(0.0, sec), preferredTimescale: 600)
            player.seek(to: target, toleranceBefore: .zero, toleranceAfter: .zero)
            self.sourceScrubBar.updateCurrentTime(sec)
        }
        sourceAudioWaveformView.onScrubEnded = { [weak self] in
            self?.isScrubbingSourceBar = false
        }
        sourceAudioPlaceholder.addSubview(sourceAudioWaveformView)

        sourceAudioPlayButton.translatesAutoresizingMaskIntoConstraints = false
        sourceAudioPlayButton.font = NSFont.systemFont(ofSize: 12, weight: .semibold)
        sourceAudioPlayButton.toolTip = "Riproduci / Pausa anteprima audio (Spazio, ⇧L per 2×/4×)"
        sourceAudioPlayButton.target = self
        sourceAudioPlayButton.action = #selector(onAudioPreviewPlayClicked)
        sourceAudioPlaceholder.addSubview(sourceAudioPlayButton)

        sourceOfflineOverlay.translatesAutoresizingMaskIntoConstraints = false
        sourceOfflineOverlay.wantsLayer = true
        sourceOfflineOverlay.layer?.backgroundColor = NSColor(calibratedRed: 0.14, green: 0.02, blue: 0.03, alpha: 0.96).cgColor
        sourceOfflineOverlay.isHidden = true
        sourcePreviewContainer.addSubview(sourceOfflineOverlay)

        sourceOfflineTitleLabel.translatesAutoresizingMaskIntoConstraints = false
        sourceOfflineTitleLabel.font = NSFont.systemFont(ofSize: 22, weight: .heavy)
        sourceOfflineTitleLabel.textColor = NSColor.systemRed
        sourceOfflineTitleLabel.alignment = .center
        sourceOfflineOverlay.addSubview(sourceOfflineTitleLabel)

        sourceOfflinePathLabel.translatesAutoresizingMaskIntoConstraints = false
        sourceOfflinePathLabel.font = NSFont.monospacedSystemFont(ofSize: 10.5, weight: .regular)
        sourceOfflinePathLabel.textColor = NSColor(calibratedRed: 1.0, green: 0.72, blue: 0.72, alpha: 0.9)
        sourceOfflinePathLabel.alignment = .center
        sourceOfflinePathLabel.lineBreakMode = .byTruncatingMiddle
        sourceOfflineOverlay.addSubview(sourceOfflinePathLabel)

        sourceTitlePill.translatesAutoresizingMaskIntoConstraints = false
        sourceTitlePill.wantsLayer = true
        sourceTitlePill.layer?.backgroundColor = NSColor(calibratedWhite: 0.08, alpha: 0.88).cgColor
        sourceTitlePill.layer?.cornerRadius = 5
        sourceTitlePill.layer?.borderWidth = 1.0
        sourceTitlePill.layer?.borderColor = NSColor.systemCyan.withAlphaComponent(0.45).cgColor
        sourceTitlePill.isHidden = true

        sourceTitleLabel.translatesAutoresizingMaskIntoConstraints = false
        sourceTitleLabel.font = NSFont.systemFont(ofSize: 11, weight: .semibold)
        sourceTitleLabel.textColor = .white
        sourceTitleLabel.lineBreakMode = .byTruncatingMiddle
        sourceTitlePill.addSubview(sourceTitleLabel)

        sourceCloseButton.translatesAutoresizingMaskIntoConstraints = false
        sourceCloseButton.font = NSFont.systemFont(ofSize: 11, weight: .bold)
        sourceCloseButton.toolTip = "Chiudi anteprima clip"
        sourceCloseButton.target = self
        sourceCloseButton.action = #selector(onCloseSourcePreviewClicked)
        sourceCloseButton.isHidden = true

        sourceScrubBar.translatesAutoresizingMaskIntoConstraints = false
        sourceScrubBar.isHidden = true
        sourceScrubBar.onTogglePlayPause = { [weak self] in
            self?.toggleSourcePlayPause()
        }
        sourceScrubBar.onScrubSeconds = { [weak self] sec, isStart in
            guard let self = self, let player = self.sourcePlayer else { return }
            if isStart {
                self.isScrubbingSourceBar = true
                player.pause()
                self.sourcePlaybackRate = 1.0
                self.setSourcePlayingState(false)
            }
            let target = CMTime(seconds: max(0.0, sec), preferredTimescale: 600)
            player.seek(to: target, toleranceBefore: .zero, toleranceAfter: .zero)
            self.sourceAudioWaveformView.updateCurrentTime(sec)
        }
        sourceScrubBar.onScrubEnded = { [weak self] in
            self?.isScrubbingSourceBar = false
        }

        NSLayoutConstraint.activate([
            sourcePlayerView.topAnchor.constraint(equalTo: sourcePreviewContainer.topAnchor),
            sourcePlayerView.leadingAnchor.constraint(equalTo: sourcePreviewContainer.leadingAnchor),
            sourcePlayerView.trailingAnchor.constraint(equalTo: sourcePreviewContainer.trailingAnchor),
            sourcePlayerView.bottomAnchor.constraint(equalTo: sourcePreviewContainer.bottomAnchor),

            sourceAudioPlaceholder.centerXAnchor.constraint(equalTo: sourcePreviewContainer.centerXAnchor),
            sourceAudioPlaceholder.centerYAnchor.constraint(equalTo: sourcePreviewContainer.centerYAnchor),
            sourceAudioPlaceholder.widthAnchor.constraint(lessThanOrEqualTo: sourcePreviewContainer.widthAnchor, constant: -48),
            sourceAudioPlaceholder.widthAnchor.constraint(greaterThanOrEqualToConstant: 280),

            sourceAudioArtworkView.topAnchor.constraint(equalTo: sourceAudioPlaceholder.topAnchor, constant: 20),
            sourceAudioArtworkView.centerXAnchor.constraint(equalTo: sourceAudioPlaceholder.centerXAnchor),
            sourceAudioArtworkView.widthAnchor.constraint(equalToConstant: 84),
            sourceAudioArtworkView.heightAnchor.constraint(equalToConstant: 84),

            sourceAudioTitleLabel.topAnchor.constraint(equalTo: sourceAudioArtworkView.bottomAnchor, constant: 12),
            sourceAudioTitleLabel.leadingAnchor.constraint(equalTo: sourceAudioPlaceholder.leadingAnchor, constant: 20),
            sourceAudioTitleLabel.trailingAnchor.constraint(equalTo: sourceAudioPlaceholder.trailingAnchor, constant: -20),

            sourceAudioSubtitleLabel.topAnchor.constraint(equalTo: sourceAudioTitleLabel.bottomAnchor, constant: 4),
            sourceAudioSubtitleLabel.leadingAnchor.constraint(equalTo: sourceAudioPlaceholder.leadingAnchor, constant: 20),
            sourceAudioSubtitleLabel.trailingAnchor.constraint(equalTo: sourceAudioPlaceholder.trailingAnchor, constant: -20),

            sourceAudioWaveformView.topAnchor.constraint(equalTo: sourceAudioSubtitleLabel.bottomAnchor, constant: 12),
            sourceAudioWaveformView.leadingAnchor.constraint(equalTo: sourceAudioPlaceholder.leadingAnchor, constant: 20),
            sourceAudioWaveformView.trailingAnchor.constraint(equalTo: sourceAudioPlaceholder.trailingAnchor, constant: -20),
            sourceAudioWaveformView.widthAnchor.constraint(greaterThanOrEqualToConstant: 260),
            sourceAudioWaveformView.heightAnchor.constraint(equalToConstant: 44),

            sourceAudioPlayButton.topAnchor.constraint(equalTo: sourceAudioWaveformView.bottomAnchor, constant: 12),
            sourceAudioPlayButton.centerXAnchor.constraint(equalTo: sourceAudioPlaceholder.centerXAnchor),
            sourceAudioPlayButton.heightAnchor.constraint(equalToConstant: 28),
            sourceAudioPlayButton.widthAnchor.constraint(greaterThanOrEqualToConstant: 120),
            sourceAudioPlayButton.bottomAnchor.constraint(equalTo: sourceAudioPlaceholder.bottomAnchor, constant: -20),

            sourceOfflineOverlay.topAnchor.constraint(equalTo: sourcePreviewContainer.topAnchor),
            sourceOfflineOverlay.leadingAnchor.constraint(equalTo: sourcePreviewContainer.leadingAnchor),
            sourceOfflineOverlay.trailingAnchor.constraint(equalTo: sourcePreviewContainer.trailingAnchor),
            sourceOfflineOverlay.bottomAnchor.constraint(equalTo: sourcePreviewContainer.bottomAnchor),

            sourceOfflineTitleLabel.centerXAnchor.constraint(equalTo: sourceOfflineOverlay.centerXAnchor),
            sourceOfflineTitleLabel.centerYAnchor.constraint(equalTo: sourceOfflineOverlay.centerYAnchor, constant: -10),

            sourceOfflinePathLabel.topAnchor.constraint(equalTo: sourceOfflineTitleLabel.bottomAnchor, constant: 6),
            sourceOfflinePathLabel.leadingAnchor.constraint(equalTo: sourceOfflineOverlay.leadingAnchor, constant: 24),
            sourceOfflinePathLabel.trailingAnchor.constraint(equalTo: sourceOfflineOverlay.trailingAnchor, constant: -24),

            sourceTitleLabel.leadingAnchor.constraint(equalTo: sourceTitlePill.leadingAnchor, constant: 8),
            sourceTitleLabel.trailingAnchor.constraint(equalTo: sourceTitlePill.trailingAnchor, constant: -8),
            sourceTitleLabel.centerYAnchor.constraint(equalTo: sourceTitlePill.centerYAnchor)
        ])
    }

    @objc private func onCloseSourcePreviewClicked() {
        hideSourcePreview()
    }

    @objc private func onAudioPreviewPlayClicked() {
        toggleSourcePlayPause()
    }

    public func showSourcePreview(
        item: MediaItem,
        usedRangesInTimeline: [(start: Double, end: Double)],
        audioSubtitle: String? = nil,
        isMusicLibrary: Bool = false
    ) {
        if !slipPreviewContainer.isHidden {
            hideSlipDualPreview()
        }
        gridPreviewBuildTask?.cancel()
        gridPreviewBuildTask = nil
        sourcePreviewTimelineId = nil
        sourcePreviewTimelineSignature = nil
        cleanupSourcePlayerObservers()

        let durSec = max(0.05, CMTimeGetSeconds(item.duration))
        sourceDurationSeconds = durSec
        sourcePlaybackRate = 1.0
        let isAvailable = FileManager.default.fileExists(atPath: item.effectiveURL.path)

        sourcePreviewMediaId = item.id
        isSourcePreviewActive = true
        sourcePreviewContainer.isHidden = false
        sourceTitlePill.isHidden = false
        sourceCloseButton.isHidden = false
        sourceScrubBar.isHidden = false
        zoomButton.isHidden = true
        proxyBadgeLabel.isHidden = true
        updateHybridControlsVisibility()

        if !isAvailable {
            sourcePlayer = nil
            sourcePlayerView.player = nil
            sourcePlayerView.isHidden = true
            sourceAudioPlaceholder.isHidden = true
            sourceOfflineOverlay.isHidden = false
            sourceOfflinePathLabel.stringValue = item.url.path
            sourceTitleLabel.stringValue = "Offline: \(item.name)"
            sourceScrubBar.configure(duration: durSec, current: 0.0, usedRanges: usedRangesInTimeline, isPlaying: false)
            setSourcePlayingState(false)
            updatePlaybackSpeedBadge()
            return
        }

        sourceOfflineOverlay.isHidden = true
        let playerItem = AVPlayerItem(url: item.effectiveURL)
        applyLUTToPlayerItemIfNeeded(playerItem, hasVideo: item.hasVideo)
        let player = AVPlayer(playerItem: playerItem)
        sourcePlayer = player
        sourcePlayerView.player = player

        sourceAudioPlaceholder.isHidden = item.hasVideo
        sourcePlayerView.isHidden = !item.hasVideo

        if !item.hasVideo {
            let accentColor: NSColor = isMusicLibrary ? .systemOrange : .systemGreen
            sourceAudioPlaceholder.layer?.borderColor = accentColor.withAlphaComponent(0.38).cgColor
            sourceAudioArtworkView.image = item.thumbnail
                ?? ThumbnailCache.shared.artworkThumbnail(for: item.effectiveURL)
                ?? Lucide.image(.music, size: 42, color: accentColor)
            sourceAudioTitleLabel.stringValue = item.name
            if let sub = audioSubtitle, !sub.isEmpty {
                sourceAudioSubtitleLabel.stringValue = sub
            } else {
                let ext = item.effectiveURL.pathExtension.uppercased()
                let fmt = ext.isEmpty ? "Audio" : ext
                sourceAudioSubtitleLabel.stringValue = "\(fmt) • \(item.formattedDuration)"
            }
            let audioURL = item.effectiveURL
            sourceAudioWaveformView.configure(url: audioURL, duration: durSec, accentColor: accentColor)
            if AudioWaveformCache.shared.waveformData(for: audioURL) == nil {
                AudioWaveformCache.shared.loadWaveform(for: audioURL, hasAudio: true)
            }
            sourceWaveformObserver = NotificationCenter.default.addObserver(
                forName: .waveformReadyNotification,
                object: audioURL,
                queue: .main
            ) { [weak self] _ in
                self?.sourceAudioWaveformView.needsDisplay = true
            }
        }

        sourceTitleLabel.stringValue = isMusicLibrary ? "Libreria Audio: \(item.name)" : "Sorgente: \(item.name)"
        sourceScrubBar.configure(duration: durSec, current: 0.0, usedRanges: usedRangesInTimeline, isPlaying: false)
        setSourcePlayingState(false)
        updatePlaybackSpeedBadge()

        let interval = CMTime(seconds: 0.03, preferredTimescale: 600)
        sourceTimeObserver = player.addPeriodicTimeObserver(forInterval: interval, queue: .main) { [weak self] time in
            guard let self = self, self.isSourcePreviewActive, !self.isScrubbingSourceBar else { return }
            let sec = max(0.0, CMTimeGetSeconds(time))
            self.sourceScrubBar.updateCurrentTime(sec)
            self.sourceAudioWaveformView.updateCurrentTime(sec)
        }
        sourceEndObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime,
            object: playerItem,
            queue: .main
        ) { [weak self] _ in
            guard let self = self, let p = self.sourcePlayer else { return }
            p.pause()
            p.seek(to: .zero)
            self.sourcePlaybackRate = 1.0
            self.setSourcePlayingState(false)
            self.sourceScrubBar.updateCurrentTime(0.0)
            self.sourceAudioWaveformView.updateCurrentTime(0.0)
            self.updatePlaybackSpeedBadge()
        }
    }

    public func updateSourcePreviewDuration(_ seconds: Double, forMediaId mediaId: UUID) {
        guard isSourcePreviewActive, sourcePreviewMediaId == mediaId, seconds.isFinite, seconds > 0.05 else { return }
        sourceDurationSeconds = seconds
        sourceScrubBar.updateDuration(seconds)
        sourceAudioWaveformView.updateDuration(seconds)
    }

    public func updateSourceUsedRanges(_ ranges: [(start: Double, end: Double)], forMediaId mediaId: UUID) {
        guard isSourcePreviewActive, sourcePreviewMediaId == mediaId else { return }
        sourceScrubBar.updateUsedRanges(ranges)
    }

    public func showGridTimelinePreview(timeline: TimelineModel, targetClip: TimelineClip) {
        showGridTimelinePreview(
            timeline: timeline,
            seekTime: targetClip.timelineStart,
            clipName: targetClip.mediaItem.name
        )
    }

    public func refreshGridTimelinePreviewIfActive(timeline: TimelineModel) {
        guard isSourcePreviewActive, sourcePreviewTimelineId == timeline.id else { return }
        let currentSeek = sourcePlayer?.currentTime() ?? .zero
        showGridTimelinePreview(timeline: timeline, seekTime: currentSeek, clipName: nil)
    }

    private func showGridTimelinePreview(timeline: TimelineModel, seekTime: CMTime, clipName: String?) {
        if !slipPreviewContainer.isHidden {
            hideSlipDualPreview()
        }
        let sig = Self.gridTimelinePreviewSignature(for: timeline)
        let durSec = max(0.05, CMTimeGetSeconds(timeline.totalDuration))
        let clampedSeekSec = max(0.0, min(durSec, CMTimeGetSeconds(seekTime)))
        let clampedSeekTime = CMTime(seconds: clampedSeekSec, preferredTimescale: 600)
        let titleSuffix = clipName.map { " • \($0)" } ?? ""
        let nextTitle = "Grid: \(timeline.name)\(titleSuffix)"

        if isSourcePreviewActive,
           sourcePreviewTimelineId == timeline.id,
           sourcePreviewTimelineSignature == sig,
           let existingPlayer = sourcePlayer {
            existingPlayer.pause()
            sourcePlaybackRate = 1.0
            setSourcePlayingState(false)
            sourceTitleLabel.stringValue = nextTitle
            existingPlayer.seek(to: clampedSeekTime, toleranceBefore: .zero, toleranceAfter: .zero)
            sourceScrubBar.updateCurrentTime(clampedSeekSec)
            updatePlaybackSpeedBadge()
            return
        }

        gridPreviewBuildTask?.cancel()
        cleanupSourcePlayerObservers()
        sourcePlayer?.pause()
        sourcePlayer?.replaceCurrentItem(with: nil)
        sourcePlayerView.player = nil
        sourcePlayer = nil

        sourcePreviewMediaId = nil
        sourcePreviewTimelineId = timeline.id
        sourcePreviewTimelineSignature = sig
        sourceDurationSeconds = durSec
        sourcePlaybackRate = 1.0

        isSourcePreviewActive = true
        sourcePreviewContainer.isHidden = false
        sourceTitlePill.isHidden = false
        sourceCloseButton.isHidden = false
        sourceScrubBar.isHidden = false
        zoomButton.isHidden = true
        proxyBadgeLabel.isHidden = true
        updateHybridControlsVisibility()
        sourceOfflineOverlay.isHidden = true
        sourceAudioPlaceholder.isHidden = true
        sourcePlayerView.isHidden = false

        sourceTitleLabel.stringValue = nextTitle
        sourceScrubBar.configure(duration: durSec, current: clampedSeekSec, usedRanges: [], isPlaying: false)
        setSourcePlayingState(false)
        updatePlaybackSpeedBadge()

        let hasAnyClips = timeline.videoTracks.contains(where: { !$0.clips.isEmpty })
            || timeline.audioTracks.contains(where: { !$0.clips.isEmpty })
        guard hasAnyClips else { return }

        let targetTimelineId = timeline.id
        gridPreviewBuildTask = Task { @MainActor [weak self] in
            guard let self = self else { return }
            do {
                let playerItem = try await CompositionEngine.shared.createPlayerItem(from: timeline)
                guard !Task.isCancelled,
                      self.isSourcePreviewActive,
                      self.sourcePreviewTimelineId == targetTimelineId,
                      self.sourcePreviewTimelineSignature == sig else {
                    return
                }
                let player = AVPlayer(playerItem: playerItem)
                self.sourcePlayer = player
                self.sourcePlayerView.player = player

                let interval = CMTime(seconds: 0.03, preferredTimescale: 600)
                self.sourceTimeObserver = player.addPeriodicTimeObserver(forInterval: interval, queue: .main) { [weak self] time in
                    guard let self = self, self.isSourcePreviewActive, !self.isScrubbingSourceBar else { return }
                    let sec = max(0.0, CMTimeGetSeconds(time))
                    self.sourceScrubBar.updateCurrentTime(sec)
                }
                self.sourceEndObserver = NotificationCenter.default.addObserver(
                    forName: .AVPlayerItemDidPlayToEndTime,
                    object: playerItem,
                    queue: .main
                ) { [weak self] _ in
                    guard let self = self, let p = self.sourcePlayer else { return }
                    p.pause()
                    p.seek(to: .zero)
                    self.sourcePlaybackRate = 1.0
                    self.setSourcePlayingState(false)
                    self.sourceScrubBar.updateCurrentTime(0.0)
                    self.updatePlaybackSpeedBadge()
                }
                _ = await player.seek(to: clampedSeekTime, toleranceBefore: .zero, toleranceAfter: .zero)
            } catch {
                DebugLogger.shared.log("Anteprima Timeline Grid fallita: \(error.localizedDescription)", level: .warning)
            }
        }
    }

    private static func gridTimelinePreviewSignature(for timeline: TimelineModel) -> String {
        var parts: [String] = [
            timeline.id.uuidString,
            "\(Int(timeline.format.size.width))x\(Int(timeline.format.size.height))",
            String(format: "%.3f", timeline.format.fps)
        ]
        for t in timeline.videoTracks {
            parts.append("V\(t.id):\(t.isEnabled):\(t.clips.count)")
            for c in t.clips {
                parts.append("\(c.id.uuidString):\(CMTimeGetSeconds(c.timelineStart)):\(CMTimeGetSeconds(c.duration)):\(CMTimeGetSeconds(c.sourceIn)):\(c.speed):\(c.orientation.rawValue)")
            }
        }
        for t in timeline.audioTracks {
            parts.append("A\(t.id):\(t.isEnabled):\(t.clips.count)")
            for c in t.clips {
                parts.append("\(c.id.uuidString):\(CMTimeGetSeconds(c.timelineStart)):\(CMTimeGetSeconds(c.duration)):\(CMTimeGetSeconds(c.sourceIn)):\(c.volumeDb)")
            }
        }
        return parts.joined(separator: "|")
    }

    private func setSourcePlayingState(_ playing: Bool) {
        sourceScrubBar.setPlayingState(playing)
        sourceAudioPlayButton.title = playing ? "❚❚  Pausa" : "▶  Riproduci"
        sourceAudioPlayButton.isAccentActive = playing
    }

    public func toggleSourcePlayPause() {
        guard isSourcePreviewActive, let player = sourcePlayer else { return }
        if player.rate > 0.01 {
            player.pause()
            sourcePlaybackRate = 1.0
            setSourcePlayingState(false)
        } else {
            sourcePlaybackRate = 1.0
            player.rate = 1.0
            setSourcePlayingState(true)
        }
        updatePlaybackSpeedBadge()
    }

    @discardableResult
    public func cycleSourcePlaybackSpeed() -> Float {
        guard isSourcePreviewActive, let player = sourcePlayer else { return 1.0 }
        let isCurrentlyPlaying = player.rate > 0.01
        let nextRate: Float
        if !isCurrentlyPlaying {
            nextRate = 2.0
        } else if abs(sourcePlaybackRate - 2.0) < 0.2 {
            nextRate = 4.0
        } else if sourcePlaybackRate > 2.5 {
            nextRate = 1.0
        } else {
            nextRate = 2.0
        }
        sourcePlaybackRate = nextRate
        player.rate = nextRate
        setSourcePlayingState(true)
        updatePlaybackSpeedBadge()
        return nextRate
    }

    private func updatePlaybackSpeedBadge() {
        let activeRate: Float
        if isSourcePreviewActive, let sp = sourcePlayer, sp.rate > 0.05 {
            activeRate = sourcePlaybackRate
        } else if !isSourcePreviewActive && !isAlbumPreviewActive && playbackController.isPlaying {
            activeRate = playbackController.currentPlaybackRate
        } else {
            activeRate = 1.0
        }
        if activeRate > 1.05 {
            speedBadgeLabel.stringValue = " ⚡ \(Int(activeRate.rounded()))× "
            speedBadgeLabel.isHidden = false
        } else {
            speedBadgeLabel.isHidden = true
        }
    }

    public func hideSourcePreview() {
        guard isSourcePreviewActive else { return }
        gridPreviewBuildTask?.cancel()
        gridPreviewBuildTask = nil
        cleanupSourcePlayerObservers()
        sourcePlayer?.pause()
        sourcePlayer?.replaceCurrentItem(with: nil)
        sourcePlayerView.player = nil
        sourcePlayer = nil
        sourcePlaybackRate = 1.0
        isSourcePreviewActive = false
        sourcePreviewMediaId = nil
        sourcePreviewTimelineId = nil
        sourcePreviewTimelineSignature = nil
        isScrubbingSourceBar = false
        sourcePreviewContainer.isHidden = true
        sourceTitlePill.isHidden = true
        sourceCloseButton.isHidden = true
        sourceScrubBar.isHidden = true
        zoomButton.isHidden = false
        updateProxyUI()
        updatePlaybackSpeedBadge()
        updateHybridControlsVisibility()
    }

    private func cleanupSourcePlayerObservers() {
        if let obs = sourceTimeObserver, let player = sourcePlayer {
            player.removeTimeObserver(obs)
        }
        sourceTimeObserver = nil
        if let endObs = sourceEndObserver {
            NotificationCenter.default.removeObserver(endObs)
        }
        sourceEndObserver = nil
        if let wfObs = sourceWaveformObserver {
            NotificationCenter.default.removeObserver(wfObs)
        }
        sourceWaveformObserver = nil
    }
}

private final class SourceClipScrubBar: NSView {
    var onTogglePlayPause: (() -> Void)?
    var onScrubSeconds: ((Double, Bool) -> Void)?
    var onScrubEnded: (() -> Void)?

    private var totalDuration: Double = 1.0
    private var currentSeconds: Double = 0.0
    private var usedRanges: [(start: Double, end: Double)] = []
    private var isPlaying: Bool = false
    private var isDraggingTrack: Bool = false

    private let playButton = IconActionButton(toolTip: "Riproduci / Pausa clip originale (Spazio)", isToggleMode: false)
    private let timeLabel = NSTextField(labelWithString: "00:00 / 00:00")

    override var isFlipped: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.backgroundColor = NSColor(calibratedWhite: 0.07, alpha: 0.90).cgColor
        layer?.cornerRadius = 6
        layer?.borderWidth = 1.0
        layer?.borderColor = NSColor(calibratedWhite: 0.24, alpha: 0.9).cgColor

        playButton.translatesAutoresizingMaskIntoConstraints = false
        playButton.image = Lucide.template(.play, size: 13)
        playButton.activeTintColor = .white
        playButton.target = self
        playButton.action = #selector(onPlayClicked)
        addSubview(playButton)

        timeLabel.translatesAutoresizingMaskIntoConstraints = false
        timeLabel.font = NSFont.monospacedDigitSystemFont(ofSize: 10.5, weight: .semibold)
        timeLabel.textColor = NSColor(calibratedWhite: 0.85, alpha: 1.0)
        timeLabel.alignment = .right
        addSubview(timeLabel)

        NSLayoutConstraint.activate([
            playButton.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 6),
            playButton.centerYAnchor.constraint(equalTo: centerYAnchor),
            playButton.widthAnchor.constraint(equalToConstant: 20),
            playButton.heightAnchor.constraint(equalToConstant: 20),

            timeLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
            timeLabel.centerYAnchor.constraint(equalTo: centerYAnchor),
            timeLabel.widthAnchor.constraint(equalToConstant: 82)
        ])
    }

    required init?(coder: NSCoder) { fatalError() }

    @objc private func onPlayClicked() {
        onTogglePlayPause?()
    }

    func configure(duration: Double, current: Double, usedRanges: [(start: Double, end: Double)], isPlaying: Bool) {
        self.totalDuration = max(0.05, duration)
        self.currentSeconds = max(0.0, min(self.totalDuration, current))
        self.usedRanges = usedRanges
        setPlayingState(isPlaying)
        updateTimeLabel()
        needsDisplay = true
    }

    func updateCurrentTime(_ sec: Double) {
        currentSeconds = max(0.0, min(totalDuration, sec))
        updateTimeLabel()
        needsDisplay = true
    }

    func updateDuration(_ duration: Double) {
        totalDuration = max(0.05, duration)
        currentSeconds = max(0.0, min(totalDuration, currentSeconds))
        updateTimeLabel()
        needsDisplay = true
    }

    func updateUsedRanges(_ ranges: [(start: Double, end: Double)]) {
        self.usedRanges = ranges
        needsDisplay = true
    }

    func setPlayingState(_ playing: Bool) {
        isPlaying = playing
        playButton.image = Lucide.template(playing ? .pause : .play, size: 13)
    }

    private func formatMMSS(_ sec: Double) -> String {
        let s = max(0, Int(sec.rounded(.down)))
        return String(format: "%02d:%02d", s / 60, s % 60)
    }

    private func updateTimeLabel() {
        timeLabel.stringValue = "\(formatMMSS(currentSeconds)) / \(formatMMSS(totalDuration))"
    }

    private var trackRect: CGRect {
        let startX: CGFloat = 32
        let endX = max(startX + 40, bounds.width - 96)
        return CGRect(x: startX, y: (bounds.height - 6) * 0.5, width: endX - startX, height: 6)
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let tr = trackRect
        guard tr.width > 8 else { return }

        // Traccia base dell'intera clip originale
        ctx.setFillColor(NSColor(calibratedWhite: 0.24, alpha: 1.0).cgColor)
        ctx.addPath(CGPath(roundedRect: tr, cornerWidth: 3, cornerHeight: 3, transform: nil))
        ctx.fillPath()

        // Evidenzia le parti attualmente presenti nella timeline attiva
        for seg in usedRanges {
            let s = max(0.0, min(totalDuration, seg.start))
            let e = max(s, min(totalDuration, seg.end))
            guard e > s + 0.005 else { continue }
            let x1 = tr.minX + CGFloat(s / totalDuration) * tr.width
            let x2 = tr.minX + CGFloat(e / totalDuration) * tr.width
            let w = max(3.0, x2 - x1)
            let hlRect = CGRect(x: x1, y: tr.minY - 1, width: min(tr.maxX - x1, w), height: tr.height + 2)
            ctx.setFillColor(NSColor.systemCyan.withAlphaComponent(0.92).cgColor)
            ctx.addPath(CGPath(roundedRect: hlRect, cornerWidth: 2, cornerHeight: 2, transform: nil))
            ctx.fillPath()
        }

        // Posizione corrente (testina sorgente)
        let frac = max(0.0, min(1.0, currentSeconds / totalDuration))
        let px = tr.minX + CGFloat(frac) * tr.width
        ctx.setFillColor(NSColor.white.cgColor)
        let cursorRect = CGRect(x: px - 1.5, y: tr.minY - 4, width: 3, height: tr.height + 8)
        ctx.addPath(CGPath(roundedRect: cursorRect, cornerWidth: 1.5, cornerHeight: 1.5, transform: nil))
        ctx.fillPath()
    }

    private func secondsAtPoint(_ pt: CGPoint) -> Double {
        let tr = trackRect
        guard tr.width > 1 else { return 0 }
        let norm = max(0.0, min(1.0, Double((pt.x - tr.minX) / tr.width)))
        return norm * totalDuration
    }

    override func mouseDown(with event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        let hitZone = trackRect.insetBy(dx: -4, dy: -8)
        guard hitZone.contains(pt) else {
            super.mouseDown(with: event)
            return
        }
        isDraggingTrack = true
        let sec = secondsAtPoint(pt)
        updateCurrentTime(sec)
        onScrubSeconds?(sec, true)
    }

    override func mouseDragged(with event: NSEvent) {
        guard isDraggingTrack else {
            super.mouseDragged(with: event)
            return
        }
        let pt = convert(event.locationInWindow, from: nil)
        let sec = secondsAtPoint(pt)
        updateCurrentTime(sec)
        onScrubSeconds?(sec, false)
    }

    override func mouseUp(with event: NSEvent) {
        if isDraggingTrack {
            isDraggingTrack = false
            onScrubEnded?()
        } else {
            super.mouseUp(with: event)
        }
    }
}

private final class SourceAudioWaveformView: NSView {
    var onScrubSeconds: ((Double, Bool) -> Void)?
    var onScrubEnded: (() -> Void)?

    private var audioURL: URL?
    private var totalDuration: Double = 1.0
    private var currentSeconds: Double = 0.0
    private var accentColor: NSColor = .systemGreen
    private var isDraggingWaveform: Bool = false

    override var isFlipped: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.backgroundColor = NSColor(calibratedWhite: 0.06, alpha: 0.92).cgColor
        layer?.cornerRadius = 6
        layer?.borderWidth = 1.0
        layer?.borderColor = NSColor(calibratedWhite: 0.22, alpha: 0.9).cgColor
    }

    required init?(coder: NSCoder) { fatalError() }

    func configure(url: URL, duration: Double, accentColor: NSColor) {
        self.audioURL = url
        self.totalDuration = max(0.05, duration)
        self.currentSeconds = 0.0
        self.accentColor = accentColor
        needsDisplay = true
    }

    func updateCurrentTime(_ sec: Double) {
        currentSeconds = max(0.0, min(totalDuration, sec))
        needsDisplay = true
    }

    func updateDuration(_ sec: Double) {
        totalDuration = max(0.05, sec)
        currentSeconds = max(0.0, min(totalDuration, currentSeconds))
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let inset = bounds.insetBy(dx: 6, dy: 6)
        guard inset.width > 8, inset.height > 8 else { return }

        let midY = inset.midY
        let halfH = inset.height * 0.5
        let playedFrac = max(0.0, min(1.0, currentSeconds / totalDuration))
        let playheadX = inset.minX + CGFloat(playedFrac) * inset.width

        if let url = audioURL, let wf = AudioWaveformCache.shared.waveformData(for: url), !wf.displayPeaks.isEmpty {
            let wfDur = max(0.05, wf.durationSeconds)
            let barStep: CGFloat = 3.0
            let barW: CGFloat = 2.0
            var x = inset.minX
            while x < inset.maxX {
                let frac0 = Double((x - inset.minX) / inset.width)
                let frac1 = Double((x + barStep - inset.minX) / inset.width)
                let env = wf.displayEnvelope(from: frac0 * wfDur, to: frac1 * wfDur)
                let barH = max(2.0, CGFloat(env.peak) * halfH * 1.9)
                let rect = CGRect(x: x, y: midY - barH * 0.5, width: barW, height: barH)
                let isPlayed = x <= playheadX
                ctx.setFillColor((isPlayed ? accentColor : NSColor(calibratedWhite: 0.45, alpha: 0.72)).cgColor)
                ctx.fill(rect)
                x += barStep
            }
        } else {
            ctx.setStrokeColor(NSColor(calibratedWhite: 0.35, alpha: 0.7).cgColor)
            ctx.setLineWidth(1.0)
            ctx.strokeLineSegments(between: [CGPoint(x: inset.minX, y: midY), CGPoint(x: inset.maxX, y: midY)])
        }

        ctx.setFillColor(NSColor.white.cgColor)
        ctx.fill(CGRect(x: playheadX - 1.0, y: 3, width: 2.0, height: bounds.height - 6))
    }

    private func secondsAtPoint(_ pt: CGPoint) -> Double {
        let inset = bounds.insetBy(dx: 6, dy: 6)
        guard inset.width > 1 else { return 0 }
        let norm = max(0.0, min(1.0, Double((pt.x - inset.minX) / inset.width)))
        return norm * totalDuration
    }

    override func mouseDown(with event: NSEvent) {
        isDraggingWaveform = true
        let pt = convert(event.locationInWindow, from: nil)
        let sec = secondsAtPoint(pt)
        updateCurrentTime(sec)
        onScrubSeconds?(sec, true)
    }

    override func mouseDragged(with event: NSEvent) {
        guard isDraggingWaveform else { return }
        let pt = convert(event.locationInWindow, from: nil)
        let sec = secondsAtPoint(pt)
        updateCurrentTime(sec)
        onScrubSeconds?(sec, false)
    }

    override func mouseUp(with event: NSEvent) {
        if isDraggingWaveform {
            isDraggingWaveform = false
            onScrubEnded?()
        }
    }
}

private final class ViewerZoomInteractionView: NSView {
    var onScrollZoom: ((CGFloat, CGPoint, Bool) -> Void)?
    var onPanDelta: ((CGFloat, CGFloat) -> Void)?
    var onDoubleClickReset: (() -> Void)?
    var onSingleClick: ((CGPoint) -> Void)?
    var isPanEnabled: Bool = false {
        didSet {
            if isPanEnabled != oldValue {
                window?.invalidateCursorRects(for: self)
            }
        }
    }

    private var isDraggingPan = false
    private var lastDragScreenPoint: CGPoint = .zero
    private var mouseDownLocalPoint: CGPoint = .zero
    private var didDragSinceMouseDown = false

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func resetCursorRects() {
        super.resetCursorRects()
        if isPanEnabled {
            addCursorRect(bounds, cursor: .openHand)
        }
    }

    override func scrollWheel(with event: NSEvent) {
        let local = convert(event.locationInWindow, from: nil)
        let dy = abs(event.scrollingDeltaY) >= abs(event.scrollingDeltaX) ? event.scrollingDeltaY : event.scrollingDeltaX
        if abs(dy) > 0.001 {
            onScrollZoom?(dy, local, event.hasPreciseScrollingDeltas)
        }
    }

    override func mouseDown(with event: NSEvent) {
        mouseDownLocalPoint = convert(event.locationInWindow, from: nil)
        didDragSinceMouseDown = false
        if event.clickCount == 2 {
            onDoubleClickReset?()
            return
        }
        guard isPanEnabled else {
            super.mouseDown(with: event)
            return
        }
        isDraggingPan = true
        lastDragScreenPoint = NSEvent.mouseLocation
        NSCursor.closedHand.set()
    }

    override func mouseDragged(with event: NSEvent) {
        let local = convert(event.locationInWindow, from: nil)
        if hypot(local.x - mouseDownLocalPoint.x, local.y - mouseDownLocalPoint.y) > 3.0 {
            didDragSinceMouseDown = true
        }
        guard isDraggingPan else {
            super.mouseDragged(with: event)
            return
        }
        let cur = NSEvent.mouseLocation
        let dx = cur.x - lastDragScreenPoint.x
        let dy = cur.y - lastDragScreenPoint.y
        lastDragScreenPoint = cur
        onPanDelta?(dx, dy)
    }

    override func mouseUp(with event: NSEvent) {
        let wasSimpleClick = (!didDragSinceMouseDown && event.clickCount == 1)
        let clickPt = mouseDownLocalPoint
        if isDraggingPan {
            isDraggingPan = false
            if isPanEnabled {
                NSCursor.openHand.set()
            } else {
                NSCursor.arrow.set()
            }
            if wasSimpleClick {
                onSingleClick?(clickPt)
            }
            return
        }
        if wasSimpleClick {
            onSingleClick?(clickPt)
        }
        super.mouseUp(with: event)
    }
}

private final class LUTSelectorPopoverController: NSViewController {
    private let onPresetSelected: (LUTPreset) -> Void
    private let onToggleEnabled: (Bool) -> Void
    private let enabledSwitch = NSSwitch()
    private let presetPopUp = VisionDropdownButton()
    private let removeCustomBtn = FlatButton(title: "Rimuovi")
    private let qtViewerCheck = NSButton(checkboxWithTitle: "Viewer QuickTime / Rec.709 Scene", target: nil, action: nil)

    private enum DropdownEntry {
        case preset(LUTPreset)
        case customLink(SavedCustomLUT)
    }
    private var dropdownEntries: [DropdownEntry] = []

    init(
        onPresetSelected: @escaping (LUTPreset) -> Void,
        onToggleEnabled: @escaping (Bool) -> Void
    ) {
        self.onPresetSelected = onPresetSelected
        self.onToggleEnabled = onToggleEnabled
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func loadView() {
        let root = NSView(frame: NSRect(x: 0, y: 0, width: 310, height: 184))
        root.wantsLayer = true
        root.layer?.backgroundColor = NSColor(calibratedWhite: 0.09, alpha: 1.0).cgColor
        self.view = root

        let header = NSTextField(labelWithString: "Seleziona LUT")
        header.font = NSFont.systemFont(ofSize: 13, weight: .semibold)
        header.textColor = .white
        header.translatesAutoresizingMaskIntoConstraints = false

        enabledSwitch.state = LUTEngine.shared.isEnabled ? .on : .off
        enabledSwitch.target = self
        enabledSwitch.action = #selector(onSwitchChanged)
        enabledSwitch.controlSize = .small
        enabledSwitch.translatesAutoresizingMaskIntoConstraints = false

        let presetLbl = NSTextField(labelWithString: "Profilo colore / 3D .cube")
        presetLbl.font = NSFont.systemFont(ofSize: 11, weight: .medium)
        presetLbl.textColor = NSColor(calibratedWhite: 0.68, alpha: 1.0)
        presetLbl.translatesAutoresizingMaskIntoConstraints = false

        presetPopUp.target = self
        presetPopUp.action = #selector(onPopUpChanged)
        presetPopUp.translatesAutoresizingMaskIntoConstraints = false
        reloadPresetPopUp()

        removeCustomBtn.target = self
        removeCustomBtn.action = #selector(onRemoveCustomClicked)
        removeCustomBtn.translatesAutoresizingMaskIntoConstraints = false

        let loadCubeBtn = FlatButton(title: "Carica file .cube...", target: self, action: #selector(onLoadCubeClicked))
        loadCubeBtn.translatesAutoresizingMaskIntoConstraints = false

        qtViewerCheck.state = LUTEngine.shared.matchQuickTimeRec709Viewer ? .on : .off
        qtViewerCheck.font = NSFont.systemFont(ofSize: 11, weight: .regular)
        qtViewerCheck.toolTip = "Allinea il gamma viewer macOS a DaVinci Resolve ('Viewers match QuickTime player when using Rec.709 Scene')."
        qtViewerCheck.target = self
        qtViewerCheck.action = #selector(onQtViewerToggled)
        qtViewerCheck.translatesAutoresizingMaskIntoConstraints = false

        root.addSubview(header)
        root.addSubview(enabledSwitch)
        root.addSubview(presetLbl)
        root.addSubview(presetPopUp)
        root.addSubview(removeCustomBtn)
        root.addSubview(loadCubeBtn)
        root.addSubview(qtViewerCheck)

        NSLayoutConstraint.activate([
            header.topAnchor.constraint(equalTo: root.topAnchor, constant: 14),
            header.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 14),

            enabledSwitch.centerYAnchor.constraint(equalTo: header.centerYAnchor),
            enabledSwitch.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -14),

            presetLbl.topAnchor.constraint(equalTo: header.bottomAnchor, constant: 14),
            presetLbl.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 14),

            presetPopUp.topAnchor.constraint(equalTo: presetLbl.bottomAnchor, constant: 6),
            presetPopUp.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 14),
            presetPopUp.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -14),

            removeCustomBtn.topAnchor.constraint(equalTo: presetPopUp.bottomAnchor, constant: 12),
            removeCustomBtn.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 14),
            removeCustomBtn.heightAnchor.constraint(equalToConstant: 24),
            removeCustomBtn.widthAnchor.constraint(equalToConstant: 82),

            loadCubeBtn.topAnchor.constraint(equalTo: presetPopUp.bottomAnchor, constant: 12),
            loadCubeBtn.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -14),
            loadCubeBtn.heightAnchor.constraint(equalToConstant: 24),
            loadCubeBtn.widthAnchor.constraint(equalToConstant: 136),

            qtViewerCheck.topAnchor.constraint(equalTo: loadCubeBtn.bottomAnchor, constant: 10),
            qtViewerCheck.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 14),
            qtViewerCheck.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -14)
        ])
    }

    private func reloadPresetPopUp() {
        presetPopUp.removeAllItems()
        dropdownEntries.removeAll()

        for preset in LUTPreset.allCases where preset != .custom {
            presetPopUp.addItem(withTitle: preset.rawValue)
            dropdownEntries.append(.preset(preset))
        }
        for custom in LUTEngine.shared.customLUTs {
            presetPopUp.addItem(withTitle: "★ \(custom.name)")
            dropdownEntries.append(.customLink(custom))
        }

        let engine = LUTEngine.shared
        var selectedIdx = 0
        if engine.currentPreset == .custom, let activePath = engine.activeCustomLUTPath,
           let cIdx = dropdownEntries.firstIndex(where: {
               if case .customLink(let item) = $0 { return item.path == activePath }
               return false
           }) {
            selectedIdx = cIdx
        } else if let pIdx = dropdownEntries.firstIndex(where: {
            if case .preset(let p) = $0 { return p == engine.currentPreset }
            return false
        }) {
            selectedIdx = pIdx
        }

        if !dropdownEntries.isEmpty {
            presetPopUp.selectItem(at: selectedIdx)
        }
        removeCustomBtn.isHidden = (engine.currentPreset != .custom || engine.activeCustomLUTPath == nil)
    }

    @objc private func onSwitchChanged() {
        onToggleEnabled(enabledSwitch.state == .on)
    }

    @objc private func onPopUpChanged() {
        let idx = presetPopUp.selectedIndex
        guard idx >= 0 && idx < dropdownEntries.count else { return }
        switch dropdownEntries[idx] {
        case .preset(let preset):
            onPresetSelected(preset)
        case .customLink(let saved):
            if LUTEngine.shared.selectCustomLUT(path: saved.path) {
                LUTEngine.shared.isEnabled = true
            } else {
                DebugLogger.shared.log("File LUT .cube non trovato: '\(saved.name)'. Rimosso dalla lista.", level: .warning)
                reloadPresetPopUp()
            }
        }
        enabledSwitch.state = LUTEngine.shared.isEnabled ? .on : .off
        removeCustomBtn.isHidden = (LUTEngine.shared.currentPreset != .custom || LUTEngine.shared.activeCustomLUTPath == nil)
    }

    @objc private func onRemoveCustomClicked() {
        guard let activePath = LUTEngine.shared.activeCustomLUTPath else { return }
        LUTEngine.shared.removeCustomLUT(path: activePath)
        reloadPresetPopUp()
        enabledSwitch.state = LUTEngine.shared.isEnabled ? .on : .off
    }

    @objc private func onLoadCubeClicked() {
        onPresetSelected(.custom)
    }

    @objc private func onQtViewerToggled() {
        LUTEngine.shared.matchQuickTimeRec709Viewer = (qtViewerCheck.state == .on)
    }
}
