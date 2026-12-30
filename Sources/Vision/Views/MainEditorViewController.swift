import AppKit
import AVFoundation
import UniformTypeIdentifiers

public final class MainEditorViewController: NSViewController, MediaPoolDelegate, NSSplitViewDelegate {
    private var timelineModel: TimelineModel = EditorProject.shared.activeTimeline
    private let playbackController = PlaybackController()

    private var mediaPoolVC: MediaPoolViewController!
    private var playerVC: PlayerViewController!
    private var timelineVC: TimelineViewController!
    private var audioInspectorVC: AudioInspectorViewController!
    private var inspectorWidthConstraint: NSLayoutConstraint?
    private var isInspectorVisible: Bool = false

    private let mainSplit = NSSplitView()
    private let topSplit = NSSplitView()
    private let bottomPaneContainer = NSView()
    private let coloreGridContainer = NSView()
    private let coloreGridScrollView = NSScrollView()
    private let coloreGridView = TimelineGridView()
    private let dualBottomGridContainer = NSView()
    private let dualBottomGridScrollView = NSScrollView()
    private let dualBottomGridView = TimelineGridView()
    private let dualBottomGridSwitchBtn = IconActionButton(toolTip: "Torna alla Timeline classica")
    private let dualBottomGridLinkBtn = IconActionButton(toolTip: "Link Timeline: attivo segue la timeline attiva; spento seleziona una timeline o selezione indipendente")
    private let dualBottomGridTimelinePillBtn = TimelinePillButton()
    private let dualBottomGridTrackPopUp = VisionDropdownButton()
    private let dualBottomGridCagesBtn = IconActionButton(toolTip: "Vista Gabbie (Raccolta Punti numerata sulle gabbie della timeline)")
    private let dualBottomGridInfoLabel = NSTextField(labelWithString: "")
    private let dualBottomGridScaleSlider = VisionSlider(value: 0.90, minValue: 0.70, maxValue: 1.40, defaultValue: 0.90)
    private var isBottomTimelineGridVisible: Bool = false
    private var isDualBottomGridLinked: Bool = true
    private var dualBottomCustomTimelineId: UUID? = nil
    private var isDualBottomGridCageViewEnabled: Bool = false
    private var workspaceMode: AudioInspectorViewController.WorkspaceMode = .montaggio
    private var savedInspectorVisibleBeforeColore: Bool = false
    private var isTimelineGridExpanded = false
    private var savedNormalTopSplitRatio: CGFloat = 0.42
    private var savedNormalMainSplitRatio: CGFloat = 0.52
    private let bottomNavBar = NSView()
    private let montaggioModeBtn = FlatButton(title: "Montaggio")
    private let coloreModeBtn = FlatButton(title: "Colore")
    private let activeModePill = NSView()
    private let activeModeLabel = NSTextField(labelWithString: "")

    private var projectManagerWC: ProjectManagerWindowController?
    private var historyPopover: NSPopover?
    private var historyVC: HistoryPanelViewController?

    private let projectManagerBtn = IconActionButton(toolTip: "Project Manager (⌘O)", isToggleMode: false)
    private let copyDebugBtn = FlatButton(title: "Log")
    private let autosaveStatusLabel = NSTextField(labelWithString: "● Salvato")
    private let historyBtn = IconActionButton(toolTip: "Cronologia Azioni (⌘Y)", isToggleMode: false)
    private let navUndoBtn = IconActionButton(toolTip: "Annulla (⌘Z)", isToggleMode: false)
    private let navRedoBtn = IconActionButton(toolTip: "Ripeti (⇧⌘Z)", isToggleMode: false)
    private let inspectorBtn = IconActionButton(toolTip: "Mostra / nascondi Inspector Audio (⌘I)")
    private let bgJobsIndicatorBtn = FlatButton(title: "")
    private let utilityMenuBtn = IconActionButton(toolTip: "Impostazioni, Tastiera, Log & Cache", isToggleMode: false)
    private let keyboardBtn = IconActionButton(toolTip: "Scorciatoie da tastiera", isToggleMode: false)

    private var activeSection: FocusedSection = .timeline
    private var savedTimelineBeforeCompare: TimelineModel?
    private var rebuildTask: Task<Void, Never>?
    private var initialDocument: ProjectDocumentData?
    private var jogFrameAccumulator: Double = 0
    private var lastJogEventTime: CFAbsoluteTime = 0
    private var lastWheelMode: SpeedEditorWheelMode = .jog
    private var voiceIsolationObserver: Any?
    private var viRebuildWorkItem: DispatchWorkItem?
    private var videoStabilizationObserver: Any?
    private var bgJobsObserver: Any?
    private var audioDuckerObserver: Any?

    deinit {
        viRebuildWorkItem?.cancel()
        if let obs = voiceIsolationObserver {
            NotificationCenter.default.removeObserver(obs)
        }
        if let obs = bgJobsObserver {
            NotificationCenter.default.removeObserver(obs)
        }
        if let obs = audioDuckerObserver {
            NotificationCenter.default.removeObserver(obs)
        }
        if let obs = videoStabilizationObserver {
            NotificationCenter.default.removeObserver(obs)
        }
    }

    private static let autosaveTimeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "it_IT")
        formatter.timeStyle = .medium
        return formatter
    }()

    public init(initialDocument: ProjectDocumentData? = nil) {
        self.initialDocument = initialDocument
        super.init(nibName: nil, bundle: nil)
    }

    public required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    public override func loadView() {
        let root = NSView(frame: NSRect(x: 0, y: 0, width: 1200, height: 800))
        root.autoresizingMask = [.width, .height]
        root.wantsLayer = true
        root.layer?.backgroundColor = NSColor(calibratedWhite: 0.048, alpha: 1.0).cgColor

        timelineModel = EditorProject.shared.activeTimeline
        DebugLogger.shared.startPerformanceMonitoring()

        mediaPoolVC = MediaPoolViewController()
        mediaPoolVC.delegate = self
        mediaPoolVC.timelineModel = timelineModel

        playerVC = PlayerViewController(playbackController: playbackController)
        playerVC.onInspectorToggleClicked = { [weak self] in
            self?.toggleAudioInspector()
        }
        playerVC.setInspectorToggleActive(isInspectorVisible)
        playerVC.hasAnyProxyProvider = { [weak self] in
            guard let self = self else { return false }
            if self.mediaPoolVC.mediaItems.contains(where: { $0.hasProxy }) {
                return true
            }
            return EditorProject.shared.timelines.contains { tl in
                tl.videoTracks.contains { track in
                    track.clips.contains { $0.mediaItem.hasProxy }
                }
            }
        }
        playerVC.onProxyToggled = { [weak self] in
            self?.rebuildComposition()
        }
        playerVC.onHybridViewerModeSelected = { [weak self] newMode in
            guard let self = self, self.timelineModel.isHybridMode else { return }
            self.timelineModel.hybridViewerMode = newMode
            if newMode == .primary {
                self.timelineModel.activeEditingSlot = .primary
            } else if newMode == .secondary {
                self.timelineModel.activeEditingSlot = .secondary
            }
            self.syncHybridViewerAndInspector(for: self.timelineModel)
            ProjectDatabase.shared.scheduleRealtimeAutosave(project: EditorProject.shared, mediaItems: self.mediaPoolVC.mediaItems)
            self.rebuildComposition(preserveVisualSnapshot: true)
        }
        playerVC.onHybridEditingSlotSelected = { [weak self] newSlot in
            guard let self = self, self.timelineModel.isHybridMode else { return }
            self.timelineModel.activeEditingSlot = newSlot
            self.audioInspectorVC.refreshFromModel()
            ProjectDatabase.shared.scheduleRealtimeAutosave(project: EditorProject.shared, mediaItems: self.mediaPoolVC.mediaItems)
        }
        playerVC.updateProxyUI()

        timelineVC = TimelineViewController(model: timelineModel, playbackController: playbackController)
        timelineVC.onTimelineAction = { [weak self] title in
            guard let self = self else { return }
            self.mediaPoolVC.refreshTimelineGrid()
            self.mediaPoolVC.refreshMediaPoolDisplay()
            self.timelineVC.updateFPSWarningButton()
            let skipRebuildPrefixes = ["Marcatore", "Rimuovi Marcatori", "Sposta Marcatore", "Sposta Beat Marker", "Sposta Sbarra", "Elimina Marcatore", "Elimina Sbarra", "Priorità", "Rimuovi Priorità", "Blocca Clip", "Sblocca Clip", "Approva Clip", "Rimuovi Approvazione", "Beat Finder", "Colore Clip", "Modalità ", "Sorgente come "]
            if !skipRebuildPrefixes.contains(where: { title.hasPrefix($0) }) {
                self.rebuildComposition()
            }
            if !self.timelineModel.isTemporaryCompare {
                HistoryManager.shared.record(title: title, project: EditorProject.shared, mediaItems: self.mediaPoolVC.mediaItems)
            }
            self.refreshSourcePreviewUsedRangesIfNeeded()
        }
        timelineVC.onTimelineModified = { [weak self] in
            self?.timelineVC.onTimelineAction?("Modifica Timeline")
        }
        timelineVC.onFormatChangedCallback = { [weak self] format in
            guard let self = self else { return }
            self.syncHybridViewerAndInspector(for: self.timelineModel)
            self.timelineVC.reloadTimelineUI()
            let nonConf = self.timelineModel.nonConformantFrameRateClips()
            if !nonConf.isEmpty {
                let tlFps = TimelineModel.formatFPSLabel(format.fps)
                self.timelineVC.showWarningToast("\(nonConf.count) clip non conformi alla timeline a \(tlFps)fps")
                DebugLogger.shared.log("⚠ Cambio formato a \(tlFps)fps: rilevate \(nonConf.count) clip con framerate non conforme.", level: .warning)
            }
        }
        timelineVC.onResolveMediaItem = { [weak self] id, url in
            guard let self = self else { return nil }
            if let id = id {
                return self.mediaPoolVC.mediaItem(for: id)
            }
            if let url = url {
                return self.mediaPoolVC.mediaItem(for: url)
            }
            return nil
        }
        timelineVC.onSectionActivated = { [weak self] in
            self?.activeSection = .timeline
        }
        timelineVC.onSwitchTimeline = { [weak self] targetTL in
            self?.didSwitchActiveTimeline(to: targetTL)
        }
        timelineVC.onExportVideo = { [weak self] in
            self?.exportActiveTimelineToVideo()
        }
        timelineVC.onExportFCPXML = { [weak self] in
            guard let self = self else { return }
            self.exportTimelineToFCPXML(self.timelineModel)
        }
        timelineVC.onSendToResolve = { [weak self] in
            self?.sendActiveTimelineToDaVinciResolve()
        }
        timelineVC.onImportDroppedURLsToTimeline = { [weak self] urls, atTime, trackIdx, isVideo in
            guard let self = self else { return }
            self.mediaPoolVC.importURLsForTimelineDrop(urls) { [weak self] loadedItems in
                guard let self = self, !loadedItems.isEmpty else { return }
                var currentT = atTime
                for item in loadedItems {
                    self.timelineModel.insertClip(
                        mediaItem: item,
                        atTime: currentT,
                        targetTrackIndex: trackIdx,
                        isTargetVideo: isVideo
                    )
                    currentT = CMTimeAdd(currentT, item.duration)
                }
                self.commitTimelineEdit(title: "Importa & Inserisci in Timeline")
            }
        }
        timelineVC.onSmartFilterChanged = { [weak self] in
            self?.rebuildComposition(preserveVisualSnapshot: false)
        }
        timelineVC.onRestoreDiscardedClips = { [weak self] ids in
            guard let self = self else { return }
            self.performSmartRestore(from: self.timelineModel, targetClipIds: ids)
        }
        timelineVC.onEnterCompareTimeline = { [weak self] compareTL in
            self?.enterTemporaryCompareTimeline(compareTL)
        }
        timelineVC.onExitCompareTimeline = { [weak self] in
            self?.exitTemporaryCompareTimeline()
        }
        timelineVC.onSlipDualPreviewUpdate = { [weak self] url, inSec, outSec, fps, clipName in
            self?.playerVC.showSlipDualPreview(url: url, inSeconds: inSec, outSeconds: outSec, fps: fps, clipName: clipName)
        }
        timelineVC.onSlipDualPreviewEnd = { [weak self] in
            self?.playerVC.hideSlipDualPreview()
        }
        timelineVC.onUserPlayheadScrubbed = { [weak self] in
            self?.playerVC.hideSourcePreview()
        }
        timelineVC.onClipDoubleClicked = { [weak self] clip in
            guard let self = self else { return }
            if let target = self.resolveTimelineGridTarget(for: clip) {
                self.mediaPoolVC.revealClipInTimelineGrid(clipId: target.clipId, trackIndex: target.trackIndex)
            }
        }
        timelineVC.onRelinkMediaItemRequested = { [weak self] item in
            self?.mediaPoolVC.relinkOrReplaceMediaItems([item], allowSingleFile: true, forceManualReplace: false)
        }
        timelineVC.onRevealInMediaPoolRequested = { [weak self] item in
            self?.mediaPoolVC.revealMediaItemInPool(item)
        }
        timelineVC.onTimelineGridToggleClicked = { [weak self] in
            self?.setBottomTimelineGridVisible(true)
        }
        timelineVC.onApplyAutoDetectedOrientations = { [weak self] orientationsById in
            self?.mediaPoolVC.applyAutoDetectedMediaOrientations(orientationsById)
        }
        timelineVC.onSelectionChanged = { [weak self] in
            self?.audioInspectorVC.refreshFromModel()
        }
        timelineVC.onAudioTrackSelected = { [weak self] _ in
            guard let self = self else { return }
            if !self.isInspectorVisible {
                self.setAudioInspectorVisible(true)
            }
            self.audioInspectorVC.refreshFromModel()
        }
        timelineVC.onAudioTrackFormatChanged = { [weak self] trackId, fmt in
            guard let self = self else { return }
            if self.timelineModel.setAudioTrackChannelFormat(trackId: trackId, format: fmt) {
                self.timelineVC.reloadTimelineUI()
                self.audioInspectorVC.refreshFromModel()
                self.commitTimelineEdit(title: "Formato Traccia A\(trackId + 1): \(fmt.displayName)", rebuild: true, preserveSelection: true)
            }
        }
        timelineVC.onAlbumModeToggled = { [weak self] isEnabled in
            guard let self = self else { return }
            if isEnabled {
                self.playbackController.pause()
                let blocks = self.timelineModel.albumFrameBlocks()
                let active = self.timelineVC.resolvedSelectedAlbumBlock() ?? blocks.first
                self.playerVC.showAlbumFrame(block: active, totalCount: blocks.count)
            } else {
                self.playerVC.hideAlbumFrame(timelineFormatSize: self.timelineModel.activeViewerDisplaySize)
                self.syncHybridViewerAndInspector(for: self.timelineModel)
            }
            self.audioInspectorVC.refreshFromModel()
        }
        timelineVC.onAlbumBlockSelected = { [weak self] block in
            guard let self = self, self.timelineModel.isAlbumMode else { return }
            let total = self.timelineModel.albumFrameBlocks().count
            self.playerVC.showAlbumFrame(block: block, totalCount: total)
            self.audioInspectorVC.refreshFromModel()
        }
        timelineVC.canStartCrossTimelineDragOutAtScreenPoint = { [weak self] screenPoint in
            guard let self = self,
                  self.mediaPoolVC.isTimelineGridVisible,
                  self.mediaPoolVC.isGridShowingDifferentTimeline else {
                return false
            }
            return self.mediaPoolVC.timelineGridScreenFrame.contains(screenPoint)
        }

        print(">>> loadView: setting up splits and views...")
        fflush(stdout)

        EditorProject.shared.onProjectChanged = { [weak self] in
            guard let self = self else { return }
            DispatchQueue.main.async {
                self.mediaPoolVC.updateTimelinePopUp()
                self.mediaPoolVC.updateFolderPopUp()
                self.mediaPoolVC.refreshMediaPoolDisplay()
                self.mediaPoolVC.refreshTimelineGrid()
                self.timelineVC.updateTimelineIndicator()
                self.playerVC.updateProxyUI()
                self.updateActiveTimelinePill()
                ProjectDatabase.shared.scheduleRealtimeAutosave(project: EditorProject.shared, mediaItems: self.mediaPoolVC.mediaItems)
            }
        }

        NotificationCenter.default.addObserver(
            forName: NSNotification.Name("ProjectSavedRealtime"),
            object: nil,
            queue: .main
        ) { [weak self] _ in
            guard let self = self else { return }
            let timeStr = Self.autosaveTimeFormatter.string(from: Date())
            self.autosaveStatusLabel.stringValue = "● Salvato (\(timeStr))"
            self.autosaveStatusLabel.textColor = NSColor.systemGreen.withAlphaComponent(0.85)
        }

        NotificationCenter.default.addObserver(
            forName: CloudSyncManager.syncStatusChangedNotification,
            object: nil,
            queue: .main
        ) { [weak self] note in
            guard let self = self else { return }
            if let pid = note.userInfo?["projectId"] as? UUID, pid != EditorProject.shared.projectId {
                return
            }
            guard CloudConfigStore.shared.isConfigured && CloudConfigStore.shared.isCloudSyncEnabled else { return }
            let pid = EditorProject.shared.projectId
            if CloudSyncManager.shared.isSyncing(projectId: pid) {
                self.autosaveStatusLabel.stringValue = "● Sync Cloud..."
                self.autosaveStatusLabel.textColor = NSColor.systemCyan.withAlphaComponent(0.9)
            } else {
                let state = CloudSyncManager.shared.syncState(forProjectId: pid, hasLocal: true)
                let timeStr = Self.autosaveTimeFormatter.string(from: Date())
                if case .synced = state {
                    self.autosaveStatusLabel.stringValue = "● Salvato • ☁ (\(timeStr))"
                    self.autosaveStatusLabel.textColor = NSColor.systemGreen.withAlphaComponent(0.85)
                } else if case .conflict = state {
                    self.autosaveStatusLabel.stringValue = "● ⚠ Conflitto Cloud"
                    self.autosaveStatusLabel.textColor = .systemOrange
                }
            }
        }

        NotificationCenter.default.addObserver(
            forName: CloudSyncManager.conflictDetectedNotification,
            object: nil,
            queue: .main
        ) { [weak self] note in
            guard let self = self,
                  let info = note.userInfo?["conflict"] as? CloudConflictInfo,
                  info.projectId == EditorProject.shared.projectId else { return }
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = "Conflitto Cloud su '\(info.projectName)'"
            alert.informativeText = "Un altro Mac ('\(info.remoteDevice.isEmpty ? "Altro Mac" : info.remoteDevice)') ha salvato la revisione \(info.remoteRevision) sul Cloud mentre lavoravi su questo progetto."
            alert.addButton(withTitle: "Tieni la mia versione (sovrascrivi Cloud)")
            alert.addButton(withTitle: "Scarica versione Cloud")
            alert.addButton(withTitle: "Salva copia conflitto")

            let handle: (NSApplication.ModalResponse) -> Void = { [weak self] resp in
                guard let self = self else { return }
                switch resp {
                case .alertFirstButtonReturn:
                    self.saveCurrentStateImmediately()
                    Task.detached(priority: .userInitiated) {
                        _ = try? await CloudSyncManager.shared.uploadProject(id: info.projectId, forceOverwrite: true)
                    }
                case .alertSecondButtonReturn:
                    Task.detached(priority: .userInitiated) { [weak self] in
                        if let doc = try? await CloudSyncManager.shared.downloadProject(id: info.projectId) {
                            await MainActor.run {
                                self?.switchToOpenedProject(doc, historyTitle: "Ripristinato da Cloud")
                            }
                        }
                    }
                case .alertThirdButtonReturn:
                    var copyDoc = ProjectDocumentData(project: EditorProject.shared, mediaItems: self.mediaPoolVC.mediaItems)
                    copyDoc.id = UUID()
                    copyDoc.name = "\(copyDoc.name) (Conflitto locale)"
                    copyDoc.updatedAt = Date()
                    ProjectDatabase.shared.saveDocumentImmediately(copyDoc)
                    Task.detached(priority: .userInitiated) { [weak self] in
                        if let doc = try? await CloudSyncManager.shared.downloadProject(id: info.projectId) {
                            await MainActor.run {
                                self?.switchToOpenedProject(doc, historyTitle: "Ripristinato da Cloud")
                            }
                        }
                    }
                default:
                    break
                }
            }

            if let win = self.view.window {
                alert.beginSheetModal(for: win, completionHandler: handle)
            } else {
                handle(alert.runModal())
            }
        }

        NotificationCenter.default.addObserver(
            forName: NSNotification.Name("VisionProjectDidRename"),
            object: nil,
            queue: .main
        ) { [weak self] note in
            guard let self = self,
                  let info = note.userInfo,
                  let pId = info["projectId"] as? UUID,
                  let newName = info["name"] as? String,
                  pId == EditorProject.shared.projectId else { return }
            EditorProject.shared.projectName = newName
            self.view.window?.title = "Vision — \(newName)"
            self.mediaPoolVC.refreshMediaPoolDisplay()
            ProjectDatabase.shared.saveProjectImmediately(project: EditorProject.shared, mediaItems: self.mediaPoolVC.mediaItems)
        }

        NotificationCenter.default.addObserver(
            forName: LUTEngine.stateChangedNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            guard let self = self else { return }
            self.rebuildComposition(preserveVisualSnapshot: true)
            self.mediaPoolVC.refreshThumbnailsForLUTChange()
            ProjectDatabase.shared.scheduleRealtimeAutosave(project: EditorProject.shared, mediaItems: self.mediaPoolVC.mediaItems)
        }

        NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.refreshDiskAvailabilityStatus()
        }

        voiceIsolationObserver = NotificationCenter.default.addObserver(
            forName: .visionVoiceIsolationStateDidChange,
            object: nil,
            queue: .main
        ) { [weak self] note in
            guard let self = self else { return }
            let stemReady = (note.userInfo?["stemReady"] as? Bool) ?? false
            self.timelineVC.reloadTimelineUI()
            if stemReady {
                self.viRebuildWorkItem?.cancel()
                let work = DispatchWorkItem { [weak self] in
                    guard let self = self else { return }
                    self.rebuildComposition(preserveVisualSnapshot: true)
                    self.timelineVC.reloadTimelineUI()
                }
                self.viRebuildWorkItem = work
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.15, execute: work)
            }
        }

        videoStabilizationObserver = NotificationCenter.default.addObserver(
            forName: .visionVideoStabilizationStateDidChange,
            object: nil,
            queue: .main
        ) { [weak self] note in
            guard let self = self else { return }
            let analysisReady = (note.userInfo?["analysisReady"] as? Bool) ?? false
            self.timelineVC.reloadTimelineUI()
            if analysisReady {
                let hasLiveCompositor = self.playbackController.player.currentItem?.videoComposition?.customVideoCompositorClass === VisionLUTCompositor.self
                if hasLiveCompositor {
                    self.playbackController.refreshCurrentVideoFrame(forceImmediate: true)
                } else {
                    self.rebuildComposition(preserveVisualSnapshot: true)
                }
            }
        }

        playbackController.addTimeObserver(self) { [weak self] time in
            guard let self = self else { return }
            guard !self.playbackController.isLoadingItem else { return }
            let sec = max(0.0, CMTimeGetSeconds(time))
            if abs(self.timelineModel.playheadSeconds - sec) > 0.005 {
                self.timelineModel.playheadSeconds = sec
                if !self.playbackController.isPlaying {
                    self.schedulePlayheadAutosave()
                }
            }
        }
        playbackController.addPlayStateObserver(self) { [weak self] isPlaying in
            guard let self = self else { return }
            if !isPlaying {
                self.timelineModel.playheadSeconds = max(0.0, CMTimeGetSeconds(self.playbackController.accurateCurrentTime))
                self.schedulePlayheadAutosave()
            }
        }

        HistoryManager.shared.onHistoryChanged = { [weak self] in
            DispatchQueue.main.async {
                self?.historyVC?.reloadHistoryUI()
                self?.updateHistoryNavButtons()
            }
        }

        // Horizontal Split: Media Pool / Timeline Grid (left) | Player Viewer (right)
        mediaPoolVC.view.translatesAutoresizingMaskIntoConstraints = false
        playerVC.view.translatesAutoresizingMaskIntoConstraints = false
        topSplit.isVertical = true
        topSplit.dividerStyle = .paneSplitter
        topSplit.delegate = self
        topSplit.translatesAutoresizingMaskIntoConstraints = false

        topSplit.addArrangedSubview(mediaPoolVC.view)
        topSplit.addArrangedSubview(playerVC.view)
        topSplit.setHoldingPriority(.init(200), forSubviewAt: 0)
        topSplit.setHoldingPriority(.init(200), forSubviewAt: 1)

        // Vertical Split: Top (Pool + Player) / Bottom (Timeline or Colore Clip Strip Grid)
        timelineVC.view.translatesAutoresizingMaskIntoConstraints = false
        bottomPaneContainer.translatesAutoresizingMaskIntoConstraints = false
        coloreGridContainer.translatesAutoresizingMaskIntoConstraints = false
        coloreGridContainer.wantsLayer = true
        coloreGridContainer.layer?.backgroundColor = NSColor(calibratedWhite: 0.050, alpha: 1.0).cgColor
        coloreGridContainer.isHidden = true

        // Colore Grid View (all video tracks, no cages)
        coloreGridView.showAllTracks = true
        coloreGridView.isCageViewActive = false
        coloreGridView.timelineModel = timelineModel
        coloreGridView.translatesAutoresizingMaskIntoConstraints = false
        coloreGridView.onClipSelected = { [weak self] clip in
            guard let self = self else { return }
            self.activeSection = .timeline
            let target = clip.timelineStart
            self.playbackController.seek(to: target)
            self.timelineVC.reloadTimelineUI()
            self.audioInspectorVC.refreshFromModel()
        }
        coloreGridView.onSelectionChanged = { [weak self] in
            guard let self = self else { return }
            self.timelineVC.reloadTimelineUI()
            self.audioInspectorVC.refreshFromModel()
        }

        let coloreHeader = NSView()
        coloreHeader.translatesAutoresizingMaskIntoConstraints = false
        coloreHeader.wantsLayer = true
        coloreHeader.layer?.backgroundColor = NSColor(calibratedWhite: 0.068, alpha: 1.0).cgColor
        let coloreTitleLbl = NSTextField(labelWithString: "CLIP TIMELINE (TUTTE LE TRACCE VIDEO)")
        coloreTitleLbl.translatesAutoresizingMaskIntoConstraints = false
        coloreTitleLbl.font = VisionFont.ui(size: 9.5, weight: .bold)
        coloreTitleLbl.textColor = NSColor(calibratedWhite: 0.62, alpha: 1.0)
        coloreHeader.addSubview(coloreTitleLbl)
        let coloreScaleIcon = NSImageView()
        coloreScaleIcon.translatesAutoresizingMaskIntoConstraints = false
        coloreScaleIcon.image = Lucide.template(.layoutGrid, size: 12)
        coloreScaleIcon.contentTintColor = .secondaryLabelColor
        coloreHeader.addSubview(coloreScaleIcon)
        let coloreScaleSlider = VisionSlider(value: 0.85, minValue: 0.75, maxValue: 1.25, defaultValue: 0.90)
        coloreScaleSlider.translatesAutoresizingMaskIntoConstraints = false
        coloreScaleSlider.target = self
        coloreScaleSlider.action = #selector(onColoreGridScaleChanged(_:))
        coloreHeader.addSubview(coloreScaleSlider)
        coloreGridView.cardScale = 0.85

        coloreGridScrollView.translatesAutoresizingMaskIntoConstraints = false
        coloreGridScrollView.drawsBackground = false
        coloreGridScrollView.hasVerticalScroller = true
        coloreGridScrollView.autohidesScrollers = true
        coloreGridScrollView.borderType = .noBorder
        coloreGridScrollView.documentView = coloreGridView

        coloreGridContainer.addSubview(coloreHeader)
        coloreGridContainer.addSubview(coloreGridScrollView)
        setupDualBottomGridUI()
        bottomPaneContainer.addSubview(timelineVC.view)
        bottomPaneContainer.addSubview(coloreGridContainer)
        bottomPaneContainer.addSubview(dualBottomGridContainer)

        NSLayoutConstraint.activate([
            timelineVC.view.topAnchor.constraint(equalTo: bottomPaneContainer.topAnchor),
            timelineVC.view.leadingAnchor.constraint(equalTo: bottomPaneContainer.leadingAnchor),
            timelineVC.view.trailingAnchor.constraint(equalTo: bottomPaneContainer.trailingAnchor),
            timelineVC.view.bottomAnchor.constraint(equalTo: bottomPaneContainer.bottomAnchor),

            coloreGridContainer.topAnchor.constraint(equalTo: bottomPaneContainer.topAnchor),
            coloreGridContainer.leadingAnchor.constraint(equalTo: bottomPaneContainer.leadingAnchor),
            coloreGridContainer.trailingAnchor.constraint(equalTo: bottomPaneContainer.trailingAnchor),
            coloreGridContainer.bottomAnchor.constraint(equalTo: bottomPaneContainer.bottomAnchor),

            dualBottomGridContainer.topAnchor.constraint(equalTo: bottomPaneContainer.topAnchor),
            dualBottomGridContainer.leadingAnchor.constraint(equalTo: bottomPaneContainer.leadingAnchor),
            dualBottomGridContainer.trailingAnchor.constraint(equalTo: bottomPaneContainer.trailingAnchor),
            dualBottomGridContainer.bottomAnchor.constraint(equalTo: bottomPaneContainer.bottomAnchor),

            coloreHeader.topAnchor.constraint(equalTo: coloreGridContainer.topAnchor),
            coloreHeader.leadingAnchor.constraint(equalTo: coloreGridContainer.leadingAnchor),
            coloreHeader.trailingAnchor.constraint(equalTo: coloreGridContainer.trailingAnchor),
            coloreHeader.heightAnchor.constraint(equalToConstant: 26),

            coloreTitleLbl.leadingAnchor.constraint(equalTo: coloreHeader.leadingAnchor, constant: 12),
            coloreTitleLbl.centerYAnchor.constraint(equalTo: coloreHeader.centerYAnchor),

            coloreScaleSlider.trailingAnchor.constraint(equalTo: coloreHeader.trailingAnchor, constant: -12),
            coloreScaleSlider.centerYAnchor.constraint(equalTo: coloreHeader.centerYAnchor),
            coloreScaleSlider.widthAnchor.constraint(equalToConstant: 80),
            coloreScaleSlider.heightAnchor.constraint(equalToConstant: 18),

            coloreScaleIcon.trailingAnchor.constraint(equalTo: coloreScaleSlider.leadingAnchor, constant: -6),
            coloreScaleIcon.centerYAnchor.constraint(equalTo: coloreHeader.centerYAnchor),
            coloreScaleIcon.widthAnchor.constraint(equalToConstant: 13),
            coloreScaleIcon.heightAnchor.constraint(equalToConstant: 13),

            coloreGridScrollView.topAnchor.constraint(equalTo: coloreHeader.bottomAnchor),
            coloreGridScrollView.leadingAnchor.constraint(equalTo: coloreGridContainer.leadingAnchor),
            coloreGridScrollView.trailingAnchor.constraint(equalTo: coloreGridContainer.trailingAnchor),
            coloreGridScrollView.bottomAnchor.constraint(equalTo: coloreGridContainer.bottomAnchor),

            coloreGridView.topAnchor.constraint(equalTo: coloreGridScrollView.contentView.topAnchor),
            coloreGridView.leadingAnchor.constraint(equalTo: coloreGridScrollView.contentView.leadingAnchor),
            coloreGridView.widthAnchor.constraint(equalTo: coloreGridScrollView.contentView.widthAnchor)
        ])

        mainSplit.isVertical = false
        mainSplit.dividerStyle = .paneSplitter
        mainSplit.delegate = self
        mainSplit.translatesAutoresizingMaskIntoConstraints = false

        mainSplit.addArrangedSubview(topSplit)
        mainSplit.addArrangedSubview(bottomPaneContainer)
        mainSplit.setHoldingPriority(.init(200), forSubviewAt: 0)
        mainSplit.setHoldingPriority(.init(200), forSubviewAt: 1)

        audioInspectorVC = AudioInspectorViewController()
        audioInspectorVC.timelineModel = timelineModel
        audioInspectorVC.currentPlayheadProvider = { [weak self] in
            self?.playbackController.accurateCurrentTime ?? .zero
        }
        audioInspectorVC.onLivePreviewChanged = { [weak self] in
            self?.timelineVC.reloadTimelineUI()
        }
        audioInspectorVC.onLiveColorPreviewChanged = { [weak self] changedIds in
            guard let self = self else { return }
            let allVideo = self.timelineModel.videoTracks.flatMap(\.clips)
            for id in changedIds {
                if let clip = allVideo.first(where: { $0.id == id }) {
                    LUTEngine.shared.updateLiveColorGrade(clip.colorGrade, for: id)
                }
            }
            if self.timelineModel.isAlbumMode {
                let blocks = self.timelineModel.albumFrameBlocks()
                let active = self.timelineVC.resolvedSelectedAlbumBlock() ?? blocks.first
                self.playerVC.showAlbumFrame(block: active, totalCount: blocks.count)
            } else if self.playbackController.player.currentItem?.videoComposition?.customVideoCompositorClass === VisionLUTCompositor.self {
                self.playbackController.refreshCurrentVideoFrame()
            } else {
                self.rebuildComposition(preserveVisualSnapshot: true)
            }
        }
        audioInspectorVC.onCommittedColorEdit = { [weak self] title in
            guard let self = self else { return }
            let hasLiveCompositor = self.playbackController.player.currentItem?.videoComposition?.customVideoCompositorClass === VisionLUTCompositor.self
            if hasLiveCompositor {
                self.playbackController.refreshCurrentVideoFrame(forceImmediate: true)
            }
            self.commitTimelineEdit(title: title, rebuild: !hasLiveCompositor, preserveSelection: true)
        }
        audioInspectorVC.onLiveTransformPreviewChanged = { [weak self] changedIds, slot in
            guard let self = self else { return }
            let allVideo = self.timelineModel.videoTracks.flatMap(\.clips)
            for id in changedIds {
                if let clip = allVideo.first(where: { $0.id == id }) {
                    let resolved = self.timelineModel.resolvedTransform(for: clip, slot: slot)
                    LiveTransformEngine.shared.update(resolved, for: id, slot: slot)
                }
            }
            if self.playbackController.player.currentItem?.videoComposition?.customVideoCompositorClass === VisionLUTCompositor.self {
                self.playbackController.refreshCurrentVideoFrame()
            } else {
                self.rebuildComposition(preserveVisualSnapshot: true)
            }
        }
        audioInspectorVC.onCommittedTransformEdit = { [weak self] title in
            guard let self = self else { return }
            let hasLiveCompositor = self.playbackController.player.currentItem?.videoComposition?.customVideoCompositorClass === VisionLUTCompositor.self
            if hasLiveCompositor {
                self.playbackController.refreshCurrentVideoFrame(forceImmediate: true)
            }
            self.commitTimelineEdit(title: title, rebuild: !hasLiveCompositor, preserveSelection: true)
        }
        audioInspectorVC.onLiveStabilizationPreviewChanged = { [weak self] changedIds in
            guard let self = self else { return }
            let allVideo = self.timelineModel.videoTracks.flatMap(\.clips)
            for id in changedIds {
                if let clip = allVideo.first(where: { $0.id == id }) {
                    LiveStabilizationEngine.shared.update(clip.stabilization, for: id)
                }
            }
            if self.playbackController.player.currentItem?.videoComposition?.customVideoCompositorClass === VisionLUTCompositor.self {
                self.playbackController.refreshCurrentVideoFrame()
            } else {
                self.rebuildComposition(preserveVisualSnapshot: true)
            }
        }
        audioInspectorVC.onCommittedStabilizationEdit = { [weak self] title in
            guard let self = self else { return }
            let hasLiveCompositor = self.playbackController.player.currentItem?.videoComposition?.customVideoCompositorClass === VisionLUTCompositor.self
            if hasLiveCompositor {
                self.playbackController.refreshCurrentVideoFrame(forceImmediate: true)
            }
            self.timelineVC.reloadTimelineUI()
            self.commitTimelineEdit(title: title, rebuild: !hasLiveCompositor, preserveSelection: true)
        }
        audioInspectorVC.onHybridEditingSlotChanged = { [weak self] _ in
            guard let self = self else { return }
            self.syncHybridViewerAndInspector(for: self.timelineModel)
            ProjectDatabase.shared.scheduleRealtimeAutosave(project: EditorProject.shared, mediaItems: self.mediaPoolVC.mediaItems)
        }
        audioInspectorVC.onVoiceIsolationChanged = { [weak self] _, shouldRebuildNow in
            guard let self = self else { return }
            self.triggerAudioCacheAudit()
            self.timelineVC.reloadTimelineUI()
            if shouldRebuildNow {
                self.rebuildComposition(preserveVisualSnapshot: true)
            }
        }
        audioInspectorVC.onAudioTrackChanged = { [weak self] _, shouldRebuildNow in
            guard let self = self else { return }
            self.triggerAudioCacheAudit()
            self.timelineVC.reloadTimelineUI()
            if shouldRebuildNow {
                self.commitTimelineEdit(title: "Impostazioni Traccia Audio", rebuild: true, preserveSelection: true)
            }
        }
        audioInspectorVC.onAudioDuckerChanged = { [weak self] forceRecompute in
            guard let self = self else { return }
            self.triggerAudioCacheAudit(forceDuckerRecompute: forceRecompute)
            self.timelineVC.reloadTimelineUI()
            self.commitTimelineEdit(title: "Auto-Ducker Audio", rebuild: true, preserveSelection: true)
        }
        audioInspectorVC.onCommittedEdit = { [weak self] title in
            self?.commitTimelineEdit(title: title, rebuild: true, preserveSelection: true)
        }
        audioInspectorVC.onCloseRequested = { [weak self] in
            self?.setAudioInspectorVisible(false)
        }
        audioInspectorVC.view.translatesAutoresizingMaskIntoConstraints = false
        audioInspectorVC.view.isHidden = true

        setupBottomNavBar()

        root.addSubview(mainSplit)
        root.addSubview(audioInspectorVC.view)
        root.addSubview(bottomNavBar)

        let inspW = audioInspectorVC.view.widthAnchor.constraint(equalToConstant: 0)
        self.inspectorWidthConstraint = inspW

        NSLayoutConstraint.activate([
            mainSplit.topAnchor.constraint(equalTo: root.topAnchor),
            mainSplit.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            mainSplit.trailingAnchor.constraint(equalTo: audioInspectorVC.view.leadingAnchor),
            mainSplit.bottomAnchor.constraint(equalTo: bottomNavBar.topAnchor),

            audioInspectorVC.view.topAnchor.constraint(equalTo: root.topAnchor),
            audioInspectorVC.view.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            audioInspectorVC.view.bottomAnchor.constraint(equalTo: bottomNavBar.topAnchor),
            inspW,

            bottomNavBar.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            bottomNavBar.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            bottomNavBar.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            bottomNavBar.heightAnchor.constraint(equalToConstant: 38)
        ])

        addChild(mediaPoolVC)
        addChild(playerVC)
        addChild(timelineVC)
        addChild(audioInspectorVC)

        self.view = root

        rebuildComposition()
        timelineVC.reloadTimelineUI()
        syncHybridViewerAndInspector(for: timelineModel)
        setupInitialProject()
        setupKeyboardMonitor()
        setupSpeedEditor()

        bgJobsObserver = NotificationCenter.default.addObserver(
            forName: BackgroundJobsManager.stateChangedNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.updateBackgroundJobsIndicator()
        }
        audioDuckerObserver = NotificationCenter.default.addObserver(
            forName: AudioDuckerEngine.stateChangedNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.timelineVC.reloadTimelineUI()
            self?.audioInspectorVC.refreshFromModel()
        }
        triggerAudioCacheAudit()

        DebugLogger.shared.log("Vision avviato. Scorciatoie: ⌘F (Schermo Intero), Z (Viewer Adatta), Spazio (Play/Pausa), 1/2/3/0 (Priorità), M/⌥M (Marcatori), Q/W/S (Trim/Spezza).", level: .info)
    }

    public override func viewDidAppear() {
        super.viewDidAppear()
        let dividerThickness = topSplit.dividerThickness
        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return }
            let totalW = self.topSplit.bounds.width
            let totalH = self.mainSplit.bounds.height
            if totalW > 560 {
                let targetX = max(260, min(totalW - 300 - dividerThickness, totalW * 0.42))
                self.topSplit.setPosition(targetX, ofDividerAt: 0)
            }
            if totalH > 380 {
                let targetY = max(200, min(totalH - 170, totalH * 0.52))
                self.mainSplit.setPosition(targetY, ofDividerAt: 0)
            }
            self.view.window?.makeKeyAndOrderFront(nil)
            self.view.window?.orderFrontRegardless()
            if let win = self.view.window {
                NotificationCenter.default.removeObserver(self, name: NSWindow.willCloseNotification, object: win)
                NotificationCenter.default.addObserver(
                    self,
                    selector: #selector(self.onMainWindowWillClose(_:)),
                    name: NSWindow.willCloseNotification,
                    object: win
                )
            }
        }
    }

    @objc private func onMainWindowWillClose(_ notification: Notification) {
        saveCurrentStateImmediately()
    }

    public func splitView(_ splitView: NSSplitView, constrainMinCoordinate proposedMinimumPosition: CGFloat, ofSubviewAt dividerIndex: Int) -> CGFloat {
        if isTimelineGridExpanded {
            if splitView === mainSplit { return 280 }
            if splitView === topSplit { return 180 }
        } else {
            if splitView === topSplit { return 250 }
            if splitView === mainSplit { return 200 }
        }
        return proposedMinimumPosition
    }

    public func splitView(_ splitView: NSSplitView, constrainMaxCoordinate proposedMaximumPosition: CGFloat, ofSubviewAt dividerIndex: Int) -> CGFloat {
        if isTimelineGridExpanded {
            if splitView === mainSplit {
                return max(280, splitView.bounds.width - splitView.dividerThickness - 340)
            }
            if splitView === topSplit {
                return max(180, splitView.bounds.height - splitView.dividerThickness - 150)
            }
        } else {
            if splitView === topSplit {
                return max(250, splitView.bounds.width - splitView.dividerThickness - 280)
            }
            if splitView === mainSplit {
                return max(200, splitView.bounds.height - splitView.dividerThickness - 160)
            }
        }
        return proposedMaximumPosition
    }

    private func resolveTimelineGridTarget(for clip: TimelineClip) -> (clipId: UUID, trackIndex: Int)? {
        for vTrack in timelineModel.videoTracks {
            if let vClip = vTrack.clips.first(where: { $0.id == clip.id }) {
                return (vClip.id, vTrack.id)
            }
        }
        if let linkId = clip.linkGroupId {
            for vTrack in timelineModel.videoTracks {
                if let linkedVideo = vTrack.clips.first(where: { $0.linkGroupId == linkId }) {
                    return (linkedVideo.id, vTrack.id)
                }
            }
        }
        return nil
    }

    public func didToggleTimelineGridExpanded(_ isExpanded: Bool) {
        guard isTimelineGridExpanded != isExpanded else { return }
        let preservedLeftW = mediaPoolVC.view.frame.width
        if isExpanded {
            if topSplit.bounds.width > 100 && preservedLeftW > 100 {
                savedNormalTopSplitRatio = max(0.2, min(0.7, preservedLeftW / topSplit.bounds.width))
            }
            if mainSplit.bounds.height > 100 {
                let topH = topSplit.frame.height
                if topH > 100 {
                    savedNormalMainSplitRatio = max(0.25, min(0.75, topH / mainSplit.bounds.height))
                }
            }
        }

        isTimelineGridExpanded = isExpanded
        mediaPoolVC.view.removeFromSuperview()
        playerVC.view.removeFromSuperview()
        timelineVC.view.removeFromSuperview()
        topSplit.removeFromSuperview()

        if isExpanded {
            topSplit.isVertical = false
            topSplit.addArrangedSubview(playerVC.view)
            topSplit.addArrangedSubview(timelineVC.view)
            topSplit.setHoldingPriority(.init(200), forSubviewAt: 0)
            topSplit.setHoldingPriority(.init(200), forSubviewAt: 1)

            mainSplit.isVertical = true
            mainSplit.addArrangedSubview(mediaPoolVC.view)
            mainSplit.addArrangedSubview(topSplit)
            mainSplit.setHoldingPriority(.init(200), forSubviewAt: 0)
            mainSplit.setHoldingPriority(.init(200), forSubviewAt: 1)

            view.layoutSubtreeIfNeeded()
            mainSplit.adjustSubviews()
            topSplit.adjustSubviews()

            let totalW = mainSplit.bounds.width
            if totalW > 600 {
                let div = mainSplit.dividerThickness
                let desiredW = preservedLeftW > 100 ? preservedLeftW : (totalW * 0.5)
                let targetLeftW = max(280, min(totalW - 340 - div, desiredW))
                mainSplit.setPosition(targetLeftW, ofDividerAt: 0)
            }
            let rightH = topSplit.bounds.height
            if rightH > 350 {
                let div = topSplit.dividerThickness
                let targetTopH = max(180, min(rightH - 150 - div, rightH * 0.52))
                topSplit.setPosition(targetTopH, ofDividerAt: 0)
            }
        } else {
            topSplit.isVertical = true
            topSplit.addArrangedSubview(mediaPoolVC.view)
            topSplit.addArrangedSubview(playerVC.view)
            topSplit.setHoldingPriority(.init(200), forSubviewAt: 0)
            topSplit.setHoldingPriority(.init(200), forSubviewAt: 1)

            mainSplit.isVertical = false
            mainSplit.addArrangedSubview(topSplit)
            mainSplit.addArrangedSubview(timelineVC.view)
            mainSplit.setHoldingPriority(.init(200), forSubviewAt: 0)
            mainSplit.setHoldingPriority(.init(200), forSubviewAt: 1)

            view.layoutSubtreeIfNeeded()
            mainSplit.adjustSubviews()
            topSplit.adjustSubviews()

            let totalH = mainSplit.bounds.height
            if totalH > 380 {
                let div = mainSplit.dividerThickness
                let targetY = max(200, min(totalH - 170 - div, totalH * savedNormalMainSplitRatio))
                mainSplit.setPosition(targetY, ofDividerAt: 0)
            }
            let totalW = topSplit.bounds.width
            if totalW > 560 {
                let div = topSplit.dividerThickness
                let desiredW = preservedLeftW > 100 ? preservedLeftW : (totalW * savedNormalTopSplitRatio)
                let targetX = max(250, min(totalW - 280 - div, desiredW))
                topSplit.setPosition(targetX, ofDividerAt: 0)
                savedNormalTopSplitRatio = max(0.2, min(0.7, targetX / totalW))
            }
        }

        DispatchQueue.main.async { [weak self] in
            self?.mediaPoolVC.refreshTimelineGrid()
            self?.timelineVC.reloadTimelineUI()
        }
    }

    public func didRequestClipContextMenuFromGrid(
        _ clip: TimelineClip,
        event: NSEvent,
        sourceView: NSView,
        extraItems: [VisionMenuItem]
    ) {
        if mediaPoolVC.isGridShowingDifferentTimeline,
           let gridTL = mediaPoolVC.effectiveGridTimelineModel {
            let targetIds: Set<UUID> = gridTL.selectedClipIds.contains(clip.id) && gridTL.selectedClipIds.count > 1
                ? gridTL.selectedClipIds
                : [clip.id]
            var items = extraItems
            if gridTL.isRejectedSelection,
               let parentTL = gridTL.resolveLinkedParentSelection(in: EditorProject.shared.timelines) {
                items.append(.action(
                    title: targetIds.count > 1 ? "Ripristina \(targetIds.count) in '\(parentTL.name)'" : "Ripristina in '\(parentTL.name)'",
                    icon: .undo2,
                    iconColor: .systemGreen,
                    shortcut: "⇧R"
                ) { [weak self] in
                    self?.performSmartRestore(from: gridTL, targetClipIds: targetIds)
                })
                items.append(.separator)
            }
            items.append(.action(title: "Anteprima nel Viewer", icon: .eye, iconColor: .systemCyan) { [weak self] in
                self?.playerVC.showGridTimelinePreview(timeline: gridTL, targetClip: clip)
            })
            let anyEnabled = gridTL.videoTracks.flatMap(\.clips).contains(where: { targetIds.contains($0.id) && $0.isEnabled })
            items.append(.action(
                title: anyEnabled
                    ? (targetIds.count > 1 ? "Disabilita clip selezionate" : "Disabilita clip")
                    : (targetIds.count > 1 ? "Abilita clip selezionate" : "Abilita clip"),
                icon: anyEnabled ? .eyeOff : .eye,
                iconColor: anyEnabled ? .secondaryLabelColor : .systemCyan,
                shortcut: "D",
                isEnabled: !clip.isEffectivelyLocked
            ) { [weak self] in
                let res = gridTL.toggleClipEnabled(ids: targetIds)
                if res.toggledCount > 0 {
                    self?.didEditTimelineGridModel(gridTL, actionTitle: res.isNowEnabled ? "Abilita Clip in Grid (D)" : "Disabilita Clip in Grid (D)")
                }
            })
            let orientTitle = targetIds.count > 1 ? "Orientamento clip selezionate" : "Orientamento clip"
            let orientChildren: [VisionMenuItem] = ClipOrientation.allCases.map { orient in
                .action(title: orient.rawValue, isSelected: clip.orientation == orient) { [weak self] in
                    let changed = gridTL.setClipOrientation(ids: targetIds, orientation: orient)
                    if changed > 0 {
                        self?.didEditTimelineGridModel(gridTL, actionTitle: targetIds.count > 1 ? "Orientamento Clip in Grid" : "Orientamento Clip")
                    }
                }
            }
            items.append(.submenu(title: orientTitle, icon: .rotateCw, items: orientChildren))
            let targetedMediaIds: Set<UUID> = Set(
                (gridTL.videoTracks.flatMap(\.clips) + gridTL.audioTracks.flatMap(\.clips))
                    .filter { targetIds.contains($0.id) }
                    .map(\.mediaItem.id)
            )
            if targetedMediaIds.count <= 1 {
                items.append(.action(title: "Trova nel Media Pool", icon: .search, iconColor: .systemCyan) { [weak self] in
                    self?.mediaPoolVC.revealMediaItemInPool(clip.mediaItem)
                })
            }
            items.append(.separator)
            items.append(.action(title: "Elimina con Scarto (Backspace)", icon: .trash, isDestructive: true) { [weak self] in
                gridTL.selectedClipIds = gridTL.selectedClipIds.isEmpty ? [clip.id] : gridTL.selectedClipIds
                gridTL.removeSelectedClipsWithoutRipple()
                self?.didEditTimelineGridModel(gridTL, actionTitle: "Elimina Clip con Scarto da Grid")
            })
            VisionMenu(items: items).show(for: event, in: sourceView)
            return
        }
        timelineVC.presentClipContextMenu(
            for: clip,
            isVideo: true,
            extraTopItems: extraItems,
            event: event,
            in: sourceView
        )
    }

    private func setupKeyboardMonitor() {
        NSEvent.addLocalMonitorForEvents(matching: .keyUp) { [weak self] event in
            guard let self = self else { return event }
            if event.keyCode == 48 {
                self.timelineVC.handleTabKeyStateChanged(isDown: false)
            }
            return event
        }

        // Keyboard monitor driven by customizable KeyboardShortcutManager bindings
        NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self = self else { return event }
            guard event.window == self.view.window, NSApp.modalWindow == nil else { return event }

            let mods = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            let isOption = mods.contains(.option)
            let isCommand = mods.contains(.command)
            let isControl = mods.contains(.control)
            let isShift = mods.contains(.shift)

            // Lascia sempre passare le scorciatoie di sistema macOS (es. ⌃⌘Q Blocca Schermo / MX Lock, ⌃⌘Space, ⌃⌘F)
            if isControl && isCommand {
                return event
            }

            let matchedBinding = KeyboardShortcutManager.shared.matchingBinding(for: event)

            // Salva progetto ovunque se usa un modificatore Command (anche dentro campi di testo)
            if let mb = matchedBinding, mb.action == .saveProject, mb.modifiers.contains(.command) {
                self.saveProjectWithFeedback()
                return nil
            }

            if let firstResponder = self.view.window?.firstResponder, firstResponder is NSTextView {
                return event
            }

            if event.keyCode == 48 {
                if !event.isARepeat {
                    self.timelineVC.handleTabKeyStateChanged(isDown: true)
                }
                return nil
            }

            if let binding = matchedBinding {
                // In Media Pool table focus, lascia che ↑/↓ navighino le righe della tabella
                if (binding.action == .stepFocalPrev || binding.action == .stepFocalNext) && self.isMediaPoolTableFocused() {
                    return event
                }

                // In Media Pool focus, Backspace/Delete elimina elementi dal Pool invece che dalla timeline
                if (binding.action == .deleteWithGap || binding.action == .rippleDelete) && self.isMediaPoolFocusedForDeletion() && (event.keyCode == 51 || event.keyCode == 117) {
                    if self.mediaPoolVC.deleteSelectedPoolItems(requireConfirmation: true) {
                        return nil
                    }
                    return event
                }

                // In Album mode, Backspace rimuove marcatore Album e ←/→ scorre gli scatti
                if self.timelineModel.isAlbumMode {
                    if binding.action == .deleteWithGap || binding.action == .rippleDelete || binding.action == .toggleMarker {
                        if self.timelineVC.deleteSelectedAlbumMarker() {
                            self.commitTimelineEdit(title: "Rimuovi Marcatore Album", rebuild: false)
                        }
                        return nil
                    }
                    if binding.action == .stepBack && !self.isMediaPoolTableFocused() {
                        self.timelineVC.stepAlbumBlock(direction: -1)
                        return nil
                    }
                    if binding.action == .stepForward && !self.isMediaPoolTableFocused() {
                        self.timelineVC.stepAlbumBlock(direction: +1)
                        return nil
                    }
                }

                self.executeCommand(binding.action)
                return nil
            }

            // Return / Numpad Enter -> Rinomina in-place l'elemento selezionato nel Media Pool
            if (event.keyCode == 36 || event.keyCode == 76),
               !isCommand && !isControl && !isOption && !isShift && self.isMediaPoolFocusedForDeletion() {
                if self.mediaPoolVC.renameSelectedPoolItemInPlace() {
                    return nil
                }
            }

            return event
        }
    }

    @discardableResult
    public func performCopy() -> Bool {
        let playhead = timelineModel.isSmartFilterActive
            ? timelineModel.realTimelineTime(forDisplayedTime: playbackController.accurateCurrentTime)
            : playbackController.accurateCurrentTime
        let count = timelineModel.copySelectedClips(atPlayhead: playhead)
        if count > 0 {
            DebugLogger.shared.log("Copiate \(count) clip negli appunti Vision.", level: .info)
            return true
        }
        DebugLogger.shared.log("Seleziona una o più clip o posiziona la testina su una clip per copiare.", level: .warning)
        return false
    }

    @discardableResult
    public func performCut() -> Bool {
        let playhead = timelineModel.isSmartFilterActive
            ? timelineModel.realTimelineTime(forDisplayedTime: playbackController.accurateCurrentTime)
            : playbackController.accurateCurrentTime
        if timelineModel.selectedClipIds.isEmpty {
            timelineModel.updateSelectionAtPlayhead(time: playhead)
        }
        let count = timelineModel.copySelectedClips(atPlayhead: playhead)
        guard count > 0 else {
            DebugLogger.shared.log("Nessuna clip selezionata da tagliare.", level: .warning)
            return false
        }
        if timelineModel.selectedClipIds.isEmpty {
            timelineModel.updateSelectionAtPlayhead(time: playhead)
        }
        timelineModel.removeSelectedClips()
        commitTimelineEdit(title: "Taglia Clip (\(count))")
        DebugLogger.shared.log("Tagliate \(count) clip negli appunti Vision.", level: .info)
        return true
    }

    @discardableResult
    public func performPaste() -> Bool {
        guard !VisionTimelineClipboard.shared.entries.isEmpty else {
            DebugLogger.shared.log("Appunti Vision vuoti: nulla da incollare.", level: .warning)
            return false
        }
        let rawPlayhead = playbackController.accurateCurrentTime
        let targetTime = timelineModel.isSmartFilterActive
            ? timelineModel.realTimelineTime(forDisplayedTime: rawPlayhead)
            : rawPlayhead
        let res = timelineModel.pasteClipboardClips(at: targetTime)
        if res.pastedCount > 0 {
            let displayEnd = timelineModel.isSmartFilterActive
                ? timelineModel.displayedTime(forRealTime: res.endTime)
                : res.endTime
            playbackController.setPlayheadForPendingReload(displayEnd)
            commitTimelineEdit(title: "Incolla Clip (\(res.pastedCount))")
            DebugLogger.shared.log("Incollate \(res.pastedCount) clip nella timeline attiva.", level: .info)
            return true
        }
        DebugLogger.shared.log("Impossibile incollare alla testina (traccia bloccata o protetta).", level: .warning)
        return false
    }

    private func isMediaPoolFocusedForDeletion() -> Bool {
        if mediaPoolVC.isTimelineGridVisible {
            return false
        }
        if activeSection == .timeline {
            return false
        }
        if activeSection == .mediaPool {
            return true
        }
        if let responderView = view.window?.firstResponder as? NSView {
            return responderView.isDescendant(of: mediaPoolVC.view)
        }
        return false
    }

    @discardableResult
    private func performBackspaceOrRippleDelete(forceRipple: Bool? = nil) -> Bool {
        if view.window?.firstResponder === self.dualBottomGridView,
           self.isBottomTimelineGridVisible,
           let gridTL = self.effectiveDualBottomGridTimelineModel,
           !gridTL.selectedClipIds.isEmpty {
            let useRippleGrid = forceRipple ?? false
            if useRippleGrid {
                if gridTL.selectedClipIds.count <= 1,
                   let selId = gridTL.selectedClipId,
                   !gridTL.activeCageIntervals().isEmpty,
                   gridTL.slotRippleDelete(clipId: selId) {
                    self.didEditTimelineGridModel(gridTL, actionTitle: "Elimina Clip Ritmica da Griglia")
                    return true
                }
                gridTL.removeSelectedClips()
                self.didEditTimelineGridModel(gridTL, actionTitle: "Elimina Clip (Ripple) da Griglia")
            } else {
                gridTL.removeSelectedClipsWithoutRipple()
                self.didEditTimelineGridModel(gridTL, actionTitle: "Elimina Clip con Scarto da Griglia")
            }
            return true
        }
        if view.window?.firstResponder === self.mediaPoolVC.timelineGridView,
           self.mediaPoolVC.isTimelineGridVisible,
           self.mediaPoolVC.isGridShowingDifferentTimeline,
           let gridTL = self.mediaPoolVC.effectiveGridTimelineModel,
           !gridTL.selectedClipIds.isEmpty {
            let useRippleGrid = forceRipple ?? false
            if useRippleGrid {
                if gridTL.selectedClipIds.count <= 1,
                   let selId = gridTL.selectedClipId,
                   !gridTL.activeCageIntervals().isEmpty,
                   gridTL.slotRippleDelete(clipId: selId) {
                    self.didEditTimelineGridModel(gridTL, actionTitle: "Elimina Clip Ritmica da Grid")
                    return true
                }
                gridTL.removeSelectedClips()
                self.didEditTimelineGridModel(gridTL, actionTitle: "Elimina Clip (Ripple) da Grid")
            } else {
                gridTL.removeSelectedClipsWithoutRipple()
                self.didEditTimelineGridModel(gridTL, actionTitle: "Elimina Clip con Scarto da Grid")
            }
            return true
        }
        if self.timelineVC.deleteSelectedMarker() {
            self.commitTimelineEdit(title: "Elimina Marcatore", rebuild: false)
            return true
        }
        let realPlayhead = self.timelineModel.isSmartFilterActive
            ? self.timelineModel.realTimelineTime(forDisplayedTime: self.playbackController.accurateCurrentTime)
            : self.playbackController.accurateCurrentTime
        if self.timelineModel.selectedClipIds.isEmpty && self.timelineModel.isSelectionFollowsPlayhead {
            self.timelineModel.updateSelectionAtPlayhead(time: realPlayhead)
        }
        let useRipple = forceRipple ?? (self.timelineModel.isRippleTrimMode || self.timelineModel.isSelection)
        if useRipple,
           self.timelineModel.selectedClipIds.count <= 1,
           let selId = self.timelineModel.selectedClipId,
           !self.timelineModel.activeCageIntervals().isEmpty {
            if self.timelineModel.slotRippleDelete(clipId: selId) {
                self.commitTimelineEdit(title: "Elimina Clip Ritmica")
                return true
            }
        }
        if !self.timelineModel.selectedClipIds.isEmpty {
            if useRipple {
                self.timelineModel.removeSelectedClips()
                self.commitTimelineEdit(title: "Elimina Clip (Ripple)")
            } else {
                self.timelineModel.removeSelectedClipsWithoutRipple()
                self.commitTimelineEdit(title: "Elimina Clip (Lascia Spazio)")
            }
            return true
        }
        return false
    }

    private func setupSpeedEditor() {
        let mgr = SpeedEditorManager.shared
        mgr.onCommandAction = { [weak self] action in
            guard NSApp.modalWindow == nil else { return }
            self?.executeCommand(action)
        }
        mgr.onWheelDelta = { [weak self] mode, delta in
            guard let self = self, NSApp.modalWindow == nil else { return }
            let sens = max(0.1, min(4.0, mgr.wheelSensitivity))
            let now = CFAbsoluteTimeGetCurrent()
            if mode != self.lastWheelMode {
                self.jogFrameAccumulator = 0
                self.lastWheelMode = mode
            }

            switch mode {
            case .jog:
                let tBefore = CMTimeGetSeconds(self.playbackController.currentTime)
                let accBefore = self.jogFrameAccumulator
                let frames = SpeedEditorManager.computeJogFrames(
                    delta: delta,
                    sensitivity: sens,
                    accumulator: &self.jogFrameAccumulator,
                    lastEventTime: &self.lastJogEventTime,
                    now: now
                )
                if frames != 0 {
                    self.playbackController.jog(byFrames: frames)
                }
                let tAfter = CMTimeGetSeconds(self.playbackController.currentTime)
                let durSec = CMTimeGetSeconds(self.playbackController.duration)
                let tlFps = self.timelineModel.format.fps
                let plFps = self.playbackController.fps
                DebugLogger.shared.log(
                    "[SPEED-JOG] delta=\(delta) sens=\(String(format: "%.2fx", sens)) (scale=\(String(format: "%.3f", SpeedEditorManager.effectiveWheelScale(for: sens)))) acc:\(String(format: "%.2f", accBefore))->\(String(format: "%.2f", self.jogFrameAccumulator)) frames=\(frames) | fps(tl=\(tlFps), pl=\(plFps)) dur=\(String(format: "%.1f", durSec))s | t:\(String(format: "%.3f", tBefore))->\(String(format: "%.3f", tAfter))s (\(String(format: "%+.3f", tAfter - tBefore))s)",
                    level: .playback
                )

            case .shuttle:
                // Valore assoluto [-4096 .. +4096] con deadzone al centro
                let deadzone: Double = 120.0
                let absRaw = Double(abs(delta))
                if absRaw < deadzone {
                    self.playbackController.setShuttleRate(0)
                    DebugLogger.shared.log("[SPEED-SHTL] raw=\(delta) sens=\(String(format: "%.2fx", sens)) rate=0.00x (deadzone)", level: .playback)
                } else {
                    let norm = min(1.0, (absRaw - deadzone) / (4096.0 - deadzone))
                    let curve = 0.25 + pow(norm, 1.65) * (7.75 * sens)
                    let signedRate = Float(delta >= 0 ? curve : -curve)
                    self.playbackController.setShuttleRate(signedRate)
                    DebugLogger.shared.log("[SPEED-SHTL] raw=\(delta) sens=\(String(format: "%.2fx", sens)) rate=\(String(format: "%.2fx", signedRate))", level: .playback)
                }

            case .scroll:
                let dx = SpeedEditorManager.computeScrollDelta(delta: delta, sensitivity: sens)
                self.timelineVC.scrollHorizontally(by: dx)
                DebugLogger.shared.log("[SPEED-SCRL] delta=\(delta) sens=\(String(format: "%.2fx", sens)) dx=\(String(format: "%.1f", dx))pt", level: .playback)
            }
        }
        mgr.start()
    }

    public func executeCommand(_ action: VisionCommandAction) {
        switch action {
        case .none:
            break
        case .playPause:
            if timelineModel.isAlbumMode || playerVC.isAlbumPreviewActive { break }
            if playerVC.isSourcePreviewActive {
                playerVC.toggleSourcePlayPause()
            } else {
                playbackController.togglePlayPause()
            }
        case .fastPlayback:
            if timelineModel.isAlbumMode || playerVC.isAlbumPreviewActive { break }
            if playerVC.isSourcePreviewActive {
                let rate = playerVC.cycleSourcePlaybackSpeed()
                DebugLogger.shared.log(rate > 1.05 ? "Anteprima Sorgente: velocità \(Int(rate))×" : "Anteprima Sorgente: velocità normale (1×)", level: .playback)
            } else {
                let rate = playbackController.cycleFastPlayback()
                DebugLogger.shared.log(rate > 1.05 ? "Riproduzione veloce: \(Int(rate))×" : "Riproduzione: velocità normale (1×)", level: .playback)
            }
        case .stepBack:
            playbackController.step(by: -1)
        case .stepForward:
            playbackController.step(by: 1)
        case .trimStart:
            let editTime = timelineModel.isSmartFilterActive
                ? timelineModel.realTimelineTime(forDisplayedTime: playbackController.accurateCurrentTime)
                : playbackController.accurateCurrentTime
            if let targetTime = timelineModel.trimClipStart(at: editTime) {
                let displayTarget = timelineModel.isSmartFilterActive
                    ? timelineModel.displayedTime(forRealTime: targetTime)
                    : targetTime
                playbackController.setPlayheadForPendingReload(displayTarget)
                commitTimelineEdit(title: "Trim Inizio Clip")
            }
        case .trimEnd:
            let editTime = timelineModel.isSmartFilterActive
                ? timelineModel.realTimelineTime(forDisplayedTime: playbackController.accurateCurrentTime)
                : playbackController.accurateCurrentTime
            if timelineModel.trimClipEnd(at: editTime) {
                commitTimelineEdit(title: "Trim Fine Clip")
            }
        case .splitClip:
            let editTime = timelineModel.isSmartFilterActive
                ? timelineModel.realTimelineTime(forDisplayedTime: playbackController.accurateCurrentTime)
                : playbackController.accurateCurrentTime
            if timelineModel.splitClip(at: editTime) {
                commitTimelineEdit(title: "Spezza Clip")
            }
        case .deleteWithGap:
            _ = performBackspaceOrRippleDelete(forceRipple: false)
        case .rippleDelete:
            _ = performBackspaceOrRippleDelete(forceRipple: true)
        case .closeGaps:
            if timelineModel.closeGapsBetweenSelectedClips() {
                commitTimelineEdit(title: "Chiudi Spazi")
            }
        case .toggleMarker:
            let res = timelineModel.toggleClipMarker(at: playbackController.accurateCurrentTime)
            if res.added > 0 || res.removed > 0 {
                commitTimelineEdit(title: res.added > 0 ? "Aggiungi Marcatore (M)" : "Rimuovi Marcatore (M)", rebuild: false)
            }
        case .clearMarkers:
            let cleared = timelineModel.clearAllClipMarkers(at: playbackController.accurateCurrentTime)
            if cleared > 0 {
                commitTimelineEdit(title: "Rimuovi Marcatori Clip", rebuild: false)
            }
        case .toggleSlowMotion:
            if timelineModel.resolvedVideoClipId() != nil {
                timelineVC.onToggleSpeedClicked()
            }
        case .toggleLock:
            let res = timelineModel.toggleSelectedClipsLock(at: playbackController.accurateCurrentTime)
            if res.toggledCount > 0 {
                commitTimelineEdit(title: res.isNowLocked ? "Blocca Clip (L)" : "Sblocca Clip (L)", rebuild: false)
            }
        case .toggleClipEnabled:
            if view.window?.firstResponder === dualBottomGridView,
               isBottomTimelineGridVisible,
               let gridTL = effectiveDualBottomGridTimelineModel,
               !gridTL.selectedClipIds.isEmpty {
                let res = gridTL.toggleClipEnabled(ids: gridTL.selectedClipIds)
                if res.toggledCount > 0 {
                    didEditTimelineGridModel(gridTL, actionTitle: res.isNowEnabled ? "Abilita Clip in Griglia (D)" : "Disabilita Clip in Griglia (D)")
                }
            } else if view.window?.firstResponder === mediaPoolVC.timelineGridView,
               mediaPoolVC.isTimelineGridVisible,
               mediaPoolVC.isGridShowingDifferentTimeline,
               let gridTL = mediaPoolVC.effectiveGridTimelineModel,
               !gridTL.selectedClipIds.isEmpty {
                let res = gridTL.toggleClipEnabled(ids: gridTL.selectedClipIds)
                if res.toggledCount > 0 {
                    didEditTimelineGridModel(gridTL, actionTitle: res.isNowEnabled ? "Abilita Clip in Grid (D)" : "Disabilita Clip in Grid (D)")
                }
            } else {
                let res = timelineModel.toggleSelectedClipsEnabled(at: playbackController.accurateCurrentTime)
                if res.toggledCount > 0 {
                    commitTimelineEdit(title: res.isNowEnabled ? "Abilita Clip (D)" : "Disabilita Clip (D)")
                }
            }
        case .restoreDiscardedClip:
            if view.window?.firstResponder === dualBottomGridView,
               isBottomTimelineGridVisible,
               let gridTL = effectiveDualBottomGridTimelineModel,
               gridTL.isRejectedSelection,
               !gridTL.selectedClipIds.isEmpty {
                performSmartRestore(from: gridTL, targetClipIds: gridTL.selectedClipIds)
            } else if view.window?.firstResponder === mediaPoolVC.timelineGridView,
               mediaPoolVC.isTimelineGridVisible,
               mediaPoolVC.isGridShowingDifferentTimeline,
               let gridTL = mediaPoolVC.effectiveGridTimelineModel,
               gridTL.isRejectedSelection,
               !gridTL.selectedClipIds.isEmpty {
                performSmartRestore(from: gridTL, targetClipIds: gridTL.selectedClipIds)
            } else if timelineModel.isRejectedSelection {
                var ids = timelineModel.selectedClipIds
                if ids.isEmpty, let underPlayhead = timelineModel.resolvedVideoClipId() {
                    ids = [underPlayhead]
                }
                if !ids.isEmpty {
                    performSmartRestore(from: timelineModel, targetClipIds: ids)
                }
            }
        case .toggleColorGrade:
            LUTEngine.shared.isColorGradeEnabled.toggle()
            playbackController.refreshCurrentVideoFrame(forceImmediate: true)
            DebugLogger.shared.log(
                "Color Grade (oltre LUT di base): \(LUTEngine.shared.isColorGradeEnabled ? "ATTIVA" : "BYPASS")",
                level: .info
            )
        case .toggleLink:
            timelineVC.onLinkToggleClicked()
        case .toggleSnap:
            timelineVC.onMagnetToggleClicked()
        case .toggleSelectionFollowsPlayhead:
            timelineVC.onSelectionFollowsPlayheadClicked()
        case .priority1, .priority2, .priority3, .priority4, .priorityClear:
            let p: Int?
            switch action {
            case .priority1: p = 1
            case .priority2: p = 2
            case .priority3: p = 3
            case .priority4: p = 4
            default: p = nil
            }
            let res = timelineModel.setClipPriority(p, at: playbackController.accurateCurrentTime)
            if res.updatedCount > 0 {
                commitTimelineEdit(title: action.displayTitle, rebuild: false, preserveSelection: true)
                DebugLogger.shared.log(res.summary, level: .info)
            } else {
                DebugLogger.shared.log("Seleziona una clip o posiziona la testina su una clip per assegnare la priorità.", level: .warning)
            }
        case .toggleApproveClip:
            let res = timelineModel.toggleSelectedClipsApproved(at: playbackController.accurateCurrentTime)
            if res.toggledCount > 0 {
                let label = res.isNowApproved ? "Approva Clip (\\)" : "Rimuovi Approvazione (\\)"
                commitTimelineEdit(title: label, rebuild: false, preserveSelection: true)
                DebugLogger.shared.log(res.isNowApproved ? "Clip approvata OK ✓ (verde, bloccata)" : "Approvazione OK rimossa", level: .info)
            } else {
                DebugLogger.shared.log("Seleziona una clip o posiziona la testina su una clip per approvarla.", level: .warning)
            }
        case .selectionMode:
            timelineVC.setRippleTrimMode(false)
        case .rippleTrimMode:
            timelineVC.setRippleTrimMode(true)
        case .colorPalette:
            timelineVC.presentColorPaletteForCurrentTarget()
        case .toggleCageLock:
            timelineVC.onCageLockToggleClicked()
        case .alignToCages:
            let res = timelineModel.alignSelectedClipsToCages(at: playbackController.accurateCurrentTime)
            if res.alignedCount > 0 {
                commitTimelineEdit(title: "Allinea alle Gabbie (⌥G)", preserveSelection: true)
                DebugLogger.shared.log("Allineate \(res.alignedCount) clip alle gabbie ritmate (±6 frame).", level: .info)
            } else {
                timelineVC.showWarningToast("Nessuna clip entro ±6 frame da una sbarra (o bloccata/materiale insufficiente).")
            }
        case .toggleSourceBounds:
            timelineVC.onSourceBoundsToggleClicked()
        case .slowMoMultiCage:
            if timelineModel.resolvedVideoClipId() != nil {
                timelineVC.onToggleSlowMoMultiCageClicked()
            }
        case .stepFocalPrev:
            stepToAdjacentFocalPoint(direction: -1)
        case .stepFocalNext:
            stepToAdjacentFocalPoint(direction: +1)
        case .selectPrevClip:
            selectAdjacentClipFromKeyboard(direction: -1)
        case .selectNextClip:
            selectAdjacentClipFromKeyboard(direction: +1)
        case .selectAll:
            if activeSection == .timeline || mediaPoolVC.isTimelineGridVisible {
                var allIds: Set<UUID> = []
                for track in timelineModel.videoTracks {
                    for clip in track.clips { allIds.insert(clip.id) }
                }
                for track in timelineModel.audioTracks {
                    for clip in track.clips { allIds.insert(clip.id) }
                }
                timelineModel.selectedClipIds = allIds
                timelineVC.reloadTimelineUI()
                mediaPoolVC.refreshTimelineGrid()
                audioInspectorVC.refreshFromModel()
                DebugLogger.shared.log("Timeline: selezionate tutte le \(allIds.count) clip.", level: .info)
            } else {
                mediaPoolVC.selectAllMediaItems()
                DebugLogger.shared.log("Media Pool: selezionati tutti gli elementi.", level: .info)
            }
        case .cut:
            _ = performCut()
        case .copy:
            _ = performCopy()
        case .paste:
            _ = performPaste()
        case .zoomFit:
            playerVC.setViewerZoomFit()
        case .saveProject:
            saveProjectWithFeedback()
        case .openProjectManager:
            openProjectManager()
        case .exportVideo:
            exportActiveTimelineToVideo()
        case .exportFCPXML:
            exportActiveTimelineToFCPXML()
        case .exportVisionProj:
            exportCurrentProjectArchive()
        case .toggleInspector:
            toggleAudioInspector()
        case .slipLeft:
            if timelineModel.selectedClipId != nil { timelineVC.onSlipLeftClicked() }
        case .slipRight:
            if timelineModel.selectedClipId != nil { timelineVC.onSlipRightClicked() }
        case .spanUp:
            if timelineModel.selectedClipId != nil { timelineVC.onSpanClicked() }
        case .spanDown:
            if let selId = timelineModel.selectedClipId {
                for track in timelineModel.videoTracks {
                    if let clip = track.clips.first(where: { $0.id == selId }), clip.span > 1 {
                        if timelineModel.setClipSpan(clipId: selId, newSpan: clip.span - 1) {
                            commitTimelineEdit(title: "Riduci Span Gabbia")
                        }
                        break
                    }
                }
            }
        case .swapLeft:
            if timelineModel.isSelection {
                if !timelineModel.selectedClipIds.isEmpty,
                   timelineModel.moveSelectedClipsInSelection(clipIds: timelineModel.selectedClipIds, direction: -1) {
                    commitTimelineEdit(title: "Sposta Clip Selezione (←)", preserveSelection: true)
                }
            } else if let selId = timelineModel.selectedClipId, timelineModel.swapAdjacentCages(clipId: selId, direction: -1) {
                commitTimelineEdit(title: "Scambia Gabbia (←)", preserveSelection: true)
            }
        case .swapRight:
            if timelineModel.isSelection {
                if !timelineModel.selectedClipIds.isEmpty,
                   timelineModel.moveSelectedClipsInSelection(clipIds: timelineModel.selectedClipIds, direction: +1) {
                    commitTimelineEdit(title: "Sposta Clip Selezione (→)", preserveSelection: true)
                }
            } else if let selId = timelineModel.selectedClipId, timelineModel.swapAdjacentCages(clipId: selId, direction: +1) {
                commitTimelineEdit(title: "Scambia Gabbia (→)", preserveSelection: true)
            }
        case .moveClipUp:
            if !timelineModel.selectedClipIds.isEmpty { moveSelectedClipsVertically(ids: timelineModel.selectedClipIds, isMovingUp: true) }
        case .moveClipDown:
            if !timelineModel.selectedClipIds.isEmpty { moveSelectedClipsVertically(ids: timelineModel.selectedClipIds, isMovingUp: false) }
        case .toggleFullScreen:
            playerVC.toggleFullScreen()
        case .undo:
            performUndo()
        case .redo:
            performRedo()
        case .openRhythmicStudio:
            timelineVC.onRhythmicStudioClicked()
        case .wheelModeJog, .wheelModeShuttle, .wheelModeScroll:
            break
        case .saveColorMemory1, .saveColorMemory2, .saveColorMemory3, .saveColorMemory4, .saveColorMemory5, .saveColorMemory6:
            if let slot = action.saveColorMemorySlot {
                saveColorMemory(slot: slot)
            }
        case .applyColorMemory1, .applyColorMemory2, .applyColorMemory3, .applyColorMemory4, .applyColorMemory5, .applyColorMemory6:
            if let slot = action.applyColorMemorySlot {
                applyColorMemory(slot: slot)
            }
        }
    }

    private func saveColorMemory(slot: Int) {
        let playhead = playbackController.accurateCurrentTime
        let videoClips = timelineModel.resolvedInspectorVideoClips(playhead: playhead)
        guard let first = videoClips.first else {
            DebugLogger.shared.log("Seleziona o posiziona la testina su una clip video per salvare Memoria \(slot) (⌥\(slot)).", level: .warning)
            return
        }
        ColorGradeMemoryBank.shared.save(first.colorGrade, toSlot: slot)
        let summary = ColorGradeMemoryBank.shared.summaryText(forSlot: slot) ?? ""
        DebugLogger.shared.log("Memoria Colore \(slot) salvata (⌥\(slot)) da '\(first.mediaItem.name)': \(summary)", level: .info)
        timelineVC.showWarningToast("Memoria \(slot) salvata (⌥\(slot))")
    }

    private func applyColorMemory(slot: Int) {
        guard let grade = ColorGradeMemoryBank.shared.grade(forSlot: slot) else {
            DebugLogger.shared.log("Memoria Colore \(slot) vuota: premi ⌥\(slot) su una clip per salvarla.", level: .warning)
            timelineVC.showWarningToast("Memoria \(slot) vuota (premi ⌥\(slot) per salvare)")
            return
        }
        let playhead = playbackController.accurateCurrentTime
        let targetClips = timelineModel.resolvedInspectorVideoClips(playhead: playhead)
        let ids = targetClips.map(\.id)
        guard !ids.isEmpty else {
            DebugLogger.shared.log("Seleziona una o più clip video (o posiziona la testina su una clip) per incollare Memoria \(slot).", level: .warning)
            return
        }
        let entry = ColorGradeClipboard.Entry(
            exposureOffset: grade.exposureOffset,
            shadows: grade.shadows,
            highlights: grade.highlights,
            wbTemp: grade.wbTemp,
            wbTint: grade.wbTint,
            contrastLum: grade.contrastLum,
            contrastNorm: grade.contrastNorm,
            hsvSaturation: grade.hsvSaturation,
            summaryLabel: "Mem \(slot)"
        )
        if timelineModel.applyColorGradeClipboard(entry, to: ids) {
            for clipId in ids {
                LUTEngine.shared.updateLiveColorGrade(grade, for: clipId)
            }
            let hasLiveCompositor = playbackController.player.currentItem?.videoComposition?.customVideoCompositorClass === VisionLUTCompositor.self
            if timelineModel.isAlbumMode {
                let blocks = timelineModel.albumFrameBlocks()
                let active = timelineVC.resolvedSelectedAlbumBlock() ?? blocks.first
                playerVC.showAlbumFrame(block: active, totalCount: blocks.count)
            } else if hasLiveCompositor {
                playbackController.refreshCurrentVideoFrame(forceImmediate: true)
            }
            audioInspectorVC.refreshFromModel()
            commitTimelineEdit(
                title: "Incolla Memoria Colore \(slot) (\(ids.count) clip)",
                rebuild: !hasLiveCompositor,
                preserveSelection: true
            )
            DebugLogger.shared.log("Incollata Memoria Colore \(slot) (⌘\(slot)) su \(ids.count) clip video.", level: .info)
            timelineVC.showWarningToast("Memoria \(slot) incollata su \(ids.count) clip")
        } else {
            DebugLogger.shared.log("Memoria Colore \(slot) già applicata (nessuna modifica o traccia bloccata 🔒).", level: .info)
        }
    }

    private func setupBottomNavBar() {
        bottomNavBar.translatesAutoresizingMaskIntoConstraints = false
        bottomNavBar.wantsLayer = true
        bottomNavBar.layer?.backgroundColor = NSColor(calibratedWhite: 0.062, alpha: 1.0).cgColor

        // Top subtle divider line
        let divider = NSView()
        divider.translatesAutoresizingMaskIntoConstraints = false
        divider.wantsLayer = true
        divider.layer?.backgroundColor = NSColor(calibratedWhite: 0.122, alpha: 1.0).cgColor
        bottomNavBar.addSubview(divider)

        // Center Workspace Mode Switcher ("Montaggio" | "Colore") + optional Temp Compare badge
        montaggioModeBtn.font = VisionFont.ui(size: 11, weight: .semibold)
        montaggioModeBtn.activeTintColor = .systemCyan
        montaggioModeBtn.target = self
        montaggioModeBtn.action = #selector(onMontaggioModeClicked)
        montaggioModeBtn.widthAnchor.constraint(greaterThanOrEqualToConstant: 82).isActive = true
        montaggioModeBtn.heightAnchor.constraint(equalToConstant: 24).isActive = true

        coloreModeBtn.font = VisionFont.ui(size: 11, weight: .semibold)
        coloreModeBtn.activeTintColor = .systemCyan
        coloreModeBtn.target = self
        coloreModeBtn.action = #selector(onColoreModeClicked)
        coloreModeBtn.widthAnchor.constraint(greaterThanOrEqualToConstant: 66).isActive = true
        coloreModeBtn.heightAnchor.constraint(equalToConstant: 24).isActive = true

        activeModePill.wantsLayer = true
        activeModePill.layer?.cornerRadius = 6
        activeModePill.layer?.borderWidth = 1.0
        activeModePill.translatesAutoresizingMaskIntoConstraints = false
        activeModePill.isHidden = true

        activeModeLabel.font = VisionFont.ui(size: 10.5, weight: .semibold)
        activeModeLabel.lineBreakMode = .byTruncatingTail
        activeModeLabel.translatesAutoresizingMaskIntoConstraints = false
        activeModePill.addSubview(activeModeLabel)

        NSLayoutConstraint.activate([
            activeModeLabel.leadingAnchor.constraint(equalTo: activeModePill.leadingAnchor, constant: 10),
            activeModeLabel.trailingAnchor.constraint(equalTo: activeModePill.trailingAnchor, constant: -10),
            activeModeLabel.centerYAnchor.constraint(equalTo: activeModePill.centerYAnchor),
            activeModePill.heightAnchor.constraint(equalToConstant: 24)
        ])

        let modeSwitcherStack = NSStackView(views: [montaggioModeBtn, coloreModeBtn, activeModePill])
        modeSwitcherStack.orientation = .horizontal
        modeSwitcherStack.spacing = 6
        modeSwitcherStack.alignment = .centerY
        modeSwitcherStack.translatesAutoresizingMaskIntoConstraints = false
        bottomNavBar.addSubview(modeSwitcherStack)

        // Left: Project Manager, Red Copy Debug Button & Autosave Status
        projectManagerBtn.image = Lucide.template(.database, size: 16)
        projectManagerBtn.activeTintColor = .systemCyan
        projectManagerBtn.target = self
        projectManagerBtn.action = #selector(openProjectManager)
        projectManagerBtn.translatesAutoresizingMaskIntoConstraints = false
        projectManagerBtn.widthAnchor.constraint(equalToConstant: 24).isActive = true
        projectManagerBtn.heightAnchor.constraint(equalToConstant: 24).isActive = true

        copyDebugBtn.title = "Log"
        copyDebugBtn.image = Lucide.image(.fileCode2, size: 12, color: NSColor(calibratedRed: 1.0, green: 0.72, blue: 0.72, alpha: 1.0))
        copyDebugBtn.imagePosition = .imageLeading
        copyDebugBtn.font = VisionFont.ui(size: 10.5, weight: .semibold)
        copyDebugBtn.customBackgroundColor = NSColor.systemRed.withAlphaComponent(0.24)
        copyDebugBtn.customBorderColor = NSColor.systemRed.withAlphaComponent(0.65)
        copyDebugBtn.customTextColor = NSColor(calibratedRed: 1.0, green: 0.75, blue: 0.75, alpha: 1.0)
        copyDebugBtn.toolTip = "Apri modale Log & Diagnostica con ricerca"
        copyDebugBtn.translatesAutoresizingMaskIntoConstraints = false
        copyDebugBtn.target = self
        copyDebugBtn.action = #selector(onCopyDebugClicked)
        copyDebugBtn.widthAnchor.constraint(equalToConstant: 64).isActive = true
        copyDebugBtn.heightAnchor.constraint(equalToConstant: 24).isActive = true

        autosaveStatusLabel.font = VisionFont.ui(size: 10, weight: .medium)
        autosaveStatusLabel.textColor = NSColor.systemGreen.withAlphaComponent(0.85)
        autosaveStatusLabel.translatesAutoresizingMaskIntoConstraints = false

        let leftStack = NSStackView(views: [projectManagerBtn, autosaveStatusLabel])
        leftStack.orientation = .horizontal
        leftStack.spacing = 10
        leftStack.alignment = .centerY
        leftStack.translatesAutoresizingMaskIntoConstraints = false
        bottomNavBar.addSubview(leftStack)

        // Right: live Background Jobs indicator, Undo, Redo, History Panel, Utility Menu (Shortcuts / Log / Cache / Jobs)
        bgJobsIndicatorBtn.translatesAutoresizingMaskIntoConstraints = false
        bgJobsIndicatorBtn.font = VisionFont.tabular(size: 10, weight: .semibold)
        bgJobsIndicatorBtn.activeTintColor = .systemOrange
        bgJobsIndicatorBtn.isAccentActive = true
        bgJobsIndicatorBtn.target = self
        bgJobsIndicatorBtn.action = #selector(onOpenBackgroundJobsClicked)
        bgJobsIndicatorBtn.heightAnchor.constraint(equalToConstant: 22).isActive = true
        bgJobsIndicatorBtn.isHidden = true

        navUndoBtn.image = Lucide.template(.undo2, size: 16)
        navUndoBtn.activeTintColor = .white
        navUndoBtn.target = self
        navUndoBtn.action = #selector(performUndoAction)
        navUndoBtn.isEnabled = false
        navUndoBtn.widthAnchor.constraint(equalToConstant: 24).isActive = true
        navUndoBtn.heightAnchor.constraint(equalToConstant: 24).isActive = true

        navRedoBtn.image = Lucide.template(.redo2, size: 16)
        navRedoBtn.activeTintColor = .white
        navRedoBtn.target = self
        navRedoBtn.action = #selector(performRedoAction)
        navRedoBtn.isEnabled = false
        navRedoBtn.widthAnchor.constraint(equalToConstant: 24).isActive = true
        navRedoBtn.heightAnchor.constraint(equalToConstant: 24).isActive = true

        historyBtn.image = Lucide.template(.history, size: 16)
        historyBtn.activeTintColor = .systemCyan
        historyBtn.target = self
        historyBtn.action = #selector(toggleHistoryPopover)
        historyBtn.widthAnchor.constraint(equalToConstant: 24).isActive = true
        historyBtn.heightAnchor.constraint(equalToConstant: 24).isActive = true

        utilityMenuBtn.image = Lucide.template(.settings2, size: 16)
        utilityMenuBtn.activeTintColor = .white
        utilityMenuBtn.target = self
        utilityMenuBtn.action = #selector(onUtilityMenuClicked)
        utilityMenuBtn.widthAnchor.constraint(equalToConstant: 24).isActive = true
        utilityMenuBtn.heightAnchor.constraint(equalToConstant: 24).isActive = true

        let rightStack = NSStackView(views: [bgJobsIndicatorBtn, navUndoBtn, navRedoBtn, historyBtn, utilityMenuBtn])
        rightStack.orientation = .horizontal
        rightStack.spacing = 10
        rightStack.alignment = .centerY
        rightStack.translatesAutoresizingMaskIntoConstraints = false
        bottomNavBar.addSubview(rightStack)

        NSLayoutConstraint.activate([
            divider.topAnchor.constraint(equalTo: bottomNavBar.topAnchor),
            divider.leadingAnchor.constraint(equalTo: bottomNavBar.leadingAnchor),
            divider.trailingAnchor.constraint(equalTo: bottomNavBar.trailingAnchor),
            divider.heightAnchor.constraint(equalToConstant: 1),

            leftStack.leadingAnchor.constraint(equalTo: bottomNavBar.leadingAnchor, constant: 14),
            leftStack.centerYAnchor.constraint(equalTo: bottomNavBar.centerYAnchor),

            modeSwitcherStack.centerXAnchor.constraint(equalTo: bottomNavBar.centerXAnchor),
            modeSwitcherStack.centerYAnchor.constraint(equalTo: bottomNavBar.centerYAnchor),

            rightStack.trailingAnchor.constraint(equalTo: bottomNavBar.trailingAnchor, constant: -14),
            rightStack.centerYAnchor.constraint(equalTo: bottomNavBar.centerYAnchor)
        ])

        updateActiveTimelinePill()
        updateHistoryNavButtons()
    }

    @objc private func onMontaggioModeClicked() {
        switchWorkspaceMode(to: .montaggio)
    }

    @objc private func onColoreModeClicked() {
        switchWorkspaceMode(to: .colore)
    }

    private func setBottomTimelineGridVisible(_ visible: Bool) {
        isBottomTimelineGridVisible = visible
        timelineVC.setTimelineGridToggleActive(visible)
        guard workspaceMode == .montaggio else { return }

        timelineVC.view.isHidden = visible
        dualBottomGridContainer.isHidden = !visible
        mediaPoolVC.forceAllowCrossTimelineDragOut = visible

        if visible {
            refreshDualBottomGrid()
        }
        mediaPoolVC.refreshTimelineGrid()
        view.layoutSubtreeIfNeeded()
    }

    @objc private func onDualBottomGridSwitchBackClicked() {
        setBottomTimelineGridVisible(false)
    }

    @objc private func onColoreGridScaleChanged(_ sender: VisionSlider) {
        coloreGridView.cardScale = CGFloat(sender.doubleValue)
    }

    // MARK: - Dual Timeline Grid Mode (Top Pool Grid + Bottom Independent Grid)

    private var effectiveDualBottomGridTimelineModel: TimelineModel? {
        if isDualBottomGridLinked {
            return timelineModel
        }
        if let cid = dualBottomCustomTimelineId,
           let match = EditorProject.shared.timelines.first(where: { $0.id == cid }) {
            return match
        }
        return timelineModel
    }

    private var isDualBottomGridShowingDifferentTimeline: Bool {
        guard let gridTL = effectiveDualBottomGridTimelineModel else { return false }
        return gridTL.id != timelineModel.id
    }

    private func setupDualBottomGridUI() {
        dualBottomGridContainer.translatesAutoresizingMaskIntoConstraints = false
        dualBottomGridContainer.wantsLayer = true
        dualBottomGridContainer.layer?.backgroundColor = NSColor(calibratedWhite: 0.050, alpha: 1.0).cgColor
        dualBottomGridContainer.isHidden = true

        let header = NSView()
        header.translatesAutoresizingMaskIntoConstraints = false
        header.wantsLayer = true
        header.layer?.backgroundColor = NSColor(calibratedWhite: 0.068, alpha: 1.0).cgColor
        dualBottomGridContainer.addSubview(header)

        dualBottomGridSwitchBtn.translatesAutoresizingMaskIntoConstraints = false
        dualBottomGridSwitchBtn.image = Lucide.template(.layoutGrid, size: 15)
        dualBottomGridSwitchBtn.activeTintColor = .systemCyan
        dualBottomGridSwitchBtn.isToggleActive = true
        dualBottomGridSwitchBtn.target = self
        dualBottomGridSwitchBtn.action = #selector(onDualBottomGridSwitchBackClicked)
        dualBottomGridSwitchBtn.widthAnchor.constraint(equalToConstant: 24).isActive = true
        dualBottomGridSwitchBtn.heightAnchor.constraint(equalToConstant: 24).isActive = true

        dualBottomGridLinkBtn.translatesAutoresizingMaskIntoConstraints = false
        dualBottomGridLinkBtn.image = Lucide.template(.link, size: 15)
        dualBottomGridLinkBtn.activeTintColor = .systemCyan
        dualBottomGridLinkBtn.isToggleActive = true
        dualBottomGridLinkBtn.target = self
        dualBottomGridLinkBtn.action = #selector(onDualBottomGridLinkToggleClicked)
        dualBottomGridLinkBtn.widthAnchor.constraint(equalToConstant: 24).isActive = true
        dualBottomGridLinkBtn.heightAnchor.constraint(equalToConstant: 24).isActive = true

        dualBottomGridTimelinePillBtn.translatesAutoresizingMaskIntoConstraints = false
        dualBottomGridTimelinePillBtn.onClicked = { [weak self] in
            self?.onDualBottomGridTimelinePillClicked()
        }

        dualBottomGridTrackPopUp.translatesAutoresizingMaskIntoConstraints = false
        dualBottomGridTrackPopUp.target = self
        dualBottomGridTrackPopUp.action = #selector(onDualBottomGridTrackChanged)
        dualBottomGridTrackPopUp.widthAnchor.constraint(greaterThanOrEqualToConstant: 64).isActive = true
        dualBottomGridTrackPopUp.heightAnchor.constraint(equalToConstant: 22).isActive = true

        dualBottomGridCagesBtn.translatesAutoresizingMaskIntoConstraints = false
        dualBottomGridCagesBtn.image = Lucide.template(.tally3, size: 15)
        dualBottomGridCagesBtn.activeTintColor = .systemCyan
        dualBottomGridCagesBtn.isToggleActive = false
        dualBottomGridCagesBtn.target = self
        dualBottomGridCagesBtn.action = #selector(onDualBottomGridCagesToggleClicked)
        dualBottomGridCagesBtn.widthAnchor.constraint(equalToConstant: 24).isActive = true
        dualBottomGridCagesBtn.heightAnchor.constraint(equalToConstant: 24).isActive = true

        dualBottomGridInfoLabel.translatesAutoresizingMaskIntoConstraints = false
        dualBottomGridInfoLabel.font = VisionFont.tabular(size: 10.5, weight: .medium)
        dualBottomGridInfoLabel.textColor = NSColor(calibratedWhite: 0.62, alpha: 1.0)

        let leftStack = NSStackView(views: [
            dualBottomGridSwitchBtn,
            dualBottomGridTimelinePillBtn,
            dualBottomGridTrackPopUp,
            dualBottomGridLinkBtn,
            dualBottomGridCagesBtn,
            dualBottomGridInfoLabel
        ])
        leftStack.translatesAutoresizingMaskIntoConstraints = false
        leftStack.orientation = .horizontal
        leftStack.alignment = .centerY
        leftStack.spacing = 6
        header.addSubview(leftStack)

        let scaleIcon = NSImageView()
        scaleIcon.translatesAutoresizingMaskIntoConstraints = false
        scaleIcon.image = Lucide.template(.zoomIn, size: 15)
        scaleIcon.contentTintColor = .secondaryLabelColor
        header.addSubview(scaleIcon)

        dualBottomGridScaleSlider.controlSize = .small
        dualBottomGridScaleSlider.isContinuous = true
        dualBottomGridScaleSlider.translatesAutoresizingMaskIntoConstraints = false
        dualBottomGridScaleSlider.target = self
        dualBottomGridScaleSlider.action = #selector(onDualBottomGridScaleChanged(_:))
        header.addSubview(dualBottomGridScaleSlider)

        dualBottomGridView.cardScale = 0.90
        dualBottomGridView.allowCrossTimelineDragOut = true
        dualBottomGridView.showAllTracks = false
        dualBottomGridView.translatesAutoresizingMaskIntoConstraints = false

        dualBottomGridView.onClipSelected = { [weak self] clip in
            guard let self = self else { return }
            self.activeSection = .timeline
            if self.isDualBottomGridShowingDifferentTimeline, let gridTL = self.effectiveDualBottomGridTimelineModel {
                self.didSelectTimelineGridClipForPreview(clip, in: gridTL)
            } else {
                self.didSelectSeekToClip(clip)
            }
        }
        dualBottomGridView.onSelectionChanged = { [weak self] in
            self?.didChangeSelectionFromGrid()
        }
        dualBottomGridView.onReorderCommitted = { [weak self] in
            guard let self = self, let gridTL = self.effectiveDualBottomGridTimelineModel else { return }
            self.didEditTimelineGridModel(gridTL, actionTitle: "Riordina Clip in Griglia")
        }
        dualBottomGridView.onSectionActivated = { [weak self] in
            self?.activeSection = .timeline
        }
        dualBottomGridView.onDropSegmentsAtSlot = { [weak self] payloads, slot, trackIdx in
            guard let self = self, let gridTL = self.effectiveDualBottomGridTimelineModel else { return }
            let resolved = self.mediaPoolVC.resolveSegmentPayloads(payloads)
            if !resolved.isEmpty,
               gridTL.insertSegmentPayloadsSequentially(resolved, atSlot: slot, trackIndex: trackIdx) {
                self.didEditTimelineGridModel(gridTL, actionTitle: "Copia Spezzoni in Griglia")
            }
        }
        dualBottomGridView.onDropSegmentsIntoCage = { [weak self] payloads, cageIdx, trackIdx in
            guard let self = self, let gridTL = self.effectiveDualBottomGridTimelineModel else { return }
            let resolved = self.mediaPoolVC.resolveSegmentPayloads(payloads)
            if !resolved.isEmpty,
               gridTL.insertSegmentPayloadsIntoCages(resolved, startingAtCageIndex: cageIdx, trackIndex: trackIdx) {
                self.didEditTimelineGridModel(gridTL, actionTitle: "Copia Spezzone in Gabbia #\(cageIdx + 1)")
            }
        }
        dualBottomGridView.onDropMediaIdsAtSlot = { [weak self] ids, slot, trackIdx in
            guard let self = self, let gridTL = self.effectiveDualBottomGridTimelineModel else { return }
            let items = ids.compactMap { self.mediaPoolVC.mediaItem(for: $0) }
            if !items.isEmpty,
               gridTL.insertMediaItemsSequentially(items, atSlot: slot, trackIndex: trackIdx) {
                self.didEditTimelineGridModel(gridTL, actionTitle: "Inserisci Clip in Griglia")
            }
        }
        dualBottomGridView.onDropMediaIdsIntoCage = { [weak self] ids, cageIdx, trackIdx in
            guard let self = self, let gridTL = self.effectiveDualBottomGridTimelineModel else { return }
            let items = ids.compactMap { self.mediaPoolVC.mediaItem(for: $0) }
            if !items.isEmpty,
               gridTL.insertMediaItemsIntoCages(items, startingAtCageIndex: cageIdx, trackIndex: trackIdx) {
                self.didEditTimelineGridModel(gridTL, actionTitle: "Inserisci Clip in Gabbia #\(cageIdx + 1)")
            }
        }
        dualBottomGridView.onDropURLsAtSlot = { [weak self] urls, slot, trackIdx in
            guard let self = self else { return }
            self.mediaPoolVC.importURLsForTimelineDrop(urls) { [weak self] items in
                guard let self = self, !items.isEmpty, let gridTL = self.effectiveDualBottomGridTimelineModel else { return }
                if gridTL.insertMediaItemsSequentially(items, atSlot: slot, trackIndex: trackIdx) {
                    self.didEditTimelineGridModel(gridTL, actionTitle: "Importa Clip in Griglia")
                }
            }
        }
        dualBottomGridView.onDropURLsIntoCage = { [weak self] urls, cageIdx, trackIdx in
            guard let self = self else { return }
            self.mediaPoolVC.importURLsForTimelineDrop(urls) { [weak self] items in
                guard let self = self, !items.isEmpty, let gridTL = self.effectiveDualBottomGridTimelineModel else { return }
                if gridTL.insertMediaItemsIntoCages(items, startingAtCageIndex: cageIdx, trackIndex: trackIdx) {
                    self.didEditTimelineGridModel(gridTL, actionTitle: "Importa Clip in Gabbia #\(cageIdx + 1)")
                }
            }
        }
        dualBottomGridView.onDropSelectionAtSlot = { [weak self] selId, slot, trackIdx in
            guard let self = self,
                  let gridTL = self.effectiveDualBottomGridTimelineModel,
                  let sel = EditorProject.shared.selectionTimelines.first(where: { $0.id == selId }) else { return }
            let selClips = sel.videoTracks.first?.clips ?? []
            let payloads = sel.makeSegmentPayloads(for: selClips.map(\.id))
            let resolved = self.mediaPoolVC.resolveSegmentPayloads(payloads, fallbackClips: selClips)
            if !resolved.isEmpty,
               gridTL.insertSegmentPayloadsSequentially(resolved, atSlot: slot, trackIndex: trackIdx) {
                self.didEditTimelineGridModel(gridTL, actionTitle: "Copia Selezione in Griglia")
            }
        }
        dualBottomGridView.onDropSelectionIntoCage = { [weak self] selId, cageIdx, trackIdx in
            guard let self = self,
                  let gridTL = self.effectiveDualBottomGridTimelineModel,
                  let sel = EditorProject.shared.selectionTimelines.first(where: { $0.id == selId }) else { return }
            let selClips = sel.videoTracks.first?.clips ?? []
            let payloads = sel.makeSegmentPayloads(for: selClips.map(\.id))
            let resolved = self.mediaPoolVC.resolveSegmentPayloads(payloads, fallbackClips: selClips)
            if !resolved.isEmpty,
               gridTL.insertSegmentPayloadsIntoCages(resolved, startingAtCageIndex: cageIdx, trackIndex: trackIdx) {
                self.didEditTimelineGridModel(gridTL, actionTitle: "Copia Selezione in Gabbia #\(cageIdx + 1)")
            }
        }
        dualBottomGridView.onMoveClipIntoCage = { [weak self] clipId, targetCageIdx, trackIdx in
            guard let self = self, let gridTL = self.effectiveDualBottomGridTimelineModel else { return false }
            if gridTL.moveClipToEmptyGridCage(clipId: clipId, toCageIndex: targetCageIdx, trackIndex: trackIdx) {
                self.didEditTimelineGridModel(gridTL, actionTitle: "Sposta Clip in Gabbia #\(targetCageIdx + 1)")
                return true
            }
            return false
        }
        dualBottomGridView.onOptionDuplicateAtSlot = { [weak self] clipIds, slot, trackIdx in
            guard let self = self, let gridTL = self.effectiveDualBottomGridTimelineModel else { return false }
            if gridTL.duplicateClipsSequentiallyFromGrid(clipIds: clipIds, atSlot: slot, trackIndex: trackIdx) {
                self.didEditTimelineGridModel(gridTL, actionTitle: "Copia Clip in Griglia (⌥+Drag)")
                return true
            }
            return false
        }
        dualBottomGridView.onOptionDuplicateIntoCage = { [weak self] clipId, targetCageIdx, trackIdx in
            guard let self = self, let gridTL = self.effectiveDualBottomGridTimelineModel else { return false }
            if gridTL.duplicateClipIntoEmptyGridCage(clipId: clipId, toCageIndex: targetCageIdx, trackIndex: trackIdx) {
                self.didEditTimelineGridModel(gridTL, actionTitle: "Copia Clip in Gabbia #\(targetCageIdx + 1) (⌥+Drag)")
                return true
            }
            return false
        }
        dualBottomGridView.onDeleteSelectedFromGrid = { [weak self] in
            guard let self = self, let gridTL = self.effectiveDualBottomGridTimelineModel else { return }
            gridTL.removeSelectedClipsWithoutRipple()
            self.didEditTimelineGridModel(gridTL, actionTitle: "Elimina Clip con Scarto da Griglia")
        }
        dualBottomGridView.onClipContextMenuRequested = { [weak self] clip, event, sourceView, extraItems in
            self?.didRequestClipContextMenuFromGrid(clip, event: event, sourceView: sourceView, extraItems: extraItems)
        }

        dualBottomGridScrollView.translatesAutoresizingMaskIntoConstraints = false
        dualBottomGridScrollView.drawsBackground = false
        dualBottomGridScrollView.hasVerticalScroller = true
        dualBottomGridScrollView.autohidesScrollers = true
        dualBottomGridScrollView.borderType = .noBorder
        dualBottomGridScrollView.documentView = dualBottomGridView

        dualBottomGridContainer.addSubview(dualBottomGridScrollView)

        NSLayoutConstraint.activate([
            header.topAnchor.constraint(equalTo: dualBottomGridContainer.topAnchor),
            header.leadingAnchor.constraint(equalTo: dualBottomGridContainer.leadingAnchor),
            header.trailingAnchor.constraint(equalTo: dualBottomGridContainer.trailingAnchor),
            header.heightAnchor.constraint(equalToConstant: 42),

            leftStack.leadingAnchor.constraint(equalTo: header.leadingAnchor, constant: 10),
            leftStack.centerYAnchor.constraint(equalTo: header.centerYAnchor),
            leftStack.trailingAnchor.constraint(lessThanOrEqualTo: scaleIcon.leadingAnchor, constant: -10),

            dualBottomGridScaleSlider.trailingAnchor.constraint(equalTo: header.trailingAnchor, constant: -10),
            dualBottomGridScaleSlider.centerYAnchor.constraint(equalTo: header.centerYAnchor),
            dualBottomGridScaleSlider.widthAnchor.constraint(equalToConstant: 86),
            dualBottomGridScaleSlider.heightAnchor.constraint(equalToConstant: 18),

            scaleIcon.trailingAnchor.constraint(equalTo: dualBottomGridScaleSlider.leadingAnchor, constant: -8),
            scaleIcon.centerYAnchor.constraint(equalTo: header.centerYAnchor),
            scaleIcon.widthAnchor.constraint(equalToConstant: 15),
            scaleIcon.heightAnchor.constraint(equalToConstant: 15),

            dualBottomGridScrollView.topAnchor.constraint(equalTo: header.bottomAnchor),
            dualBottomGridScrollView.leadingAnchor.constraint(equalTo: dualBottomGridContainer.leadingAnchor),
            dualBottomGridScrollView.trailingAnchor.constraint(equalTo: dualBottomGridContainer.trailingAnchor),
            dualBottomGridScrollView.bottomAnchor.constraint(equalTo: dualBottomGridContainer.bottomAnchor),

            dualBottomGridView.topAnchor.constraint(equalTo: dualBottomGridScrollView.contentView.topAnchor),
            dualBottomGridView.leadingAnchor.constraint(equalTo: dualBottomGridScrollView.contentView.leadingAnchor),
            dualBottomGridView.widthAnchor.constraint(equalTo: dualBottomGridScrollView.contentView.widthAnchor)
        ])
    }

    @objc private func onDualBottomGridLinkToggleClicked() {
        activeSection = .timeline
        isDualBottomGridLinked.toggle()
        if isDualBottomGridLinked {
            dualBottomCustomTimelineId = timelineModel.id
        } else if dualBottomCustomTimelineId == nil || dualBottomCustomTimelineId == timelineModel.id {
            if let alternate = EditorProject.shared.timelines.first(where: { $0.id != timelineModel.id }) {
                dualBottomCustomTimelineId = alternate.id
            } else {
                dualBottomCustomTimelineId = timelineModel.id
            }
        }
        refreshDualBottomGrid()
    }

    private func onDualBottomGridTimelinePillClicked() {
        activeSection = .timeline
        let currentGridId = effectiveDualBottomGridTimelineModel?.id
        let menuItems: [VisionMenuItem] = EditorProject.shared.timelines.map { tl in
            .action(
                title: tl.isSelection ? "\(tl.name) (Selezione)" : tl.name,
                icon: tl.isSelection ? .sparkles : .clapperboard,
                iconColor: tl.isSelection ? .systemPurple : .systemCyan,
                isSelected: tl.id == currentGridId
            ) { [weak self] in
                guard let self = self else { return }
                self.isDualBottomGridLinked = false
                self.dualBottomCustomTimelineId = tl.id
                self.refreshDualBottomGrid()
            }
        }
        VisionMenu(items: menuItems).show(below: dualBottomGridTimelinePillBtn)
    }

    @objc private func onDualBottomGridTrackChanged() {
        let idx = dualBottomGridTrackPopUp.selectedIndex
        if idx >= 0 {
            dualBottomGridView.selectedTrackIndex = idx
            dualBottomGridView.reloadData()
            refreshDualBottomGridInfo()
        }
    }

    @objc private func onDualBottomGridCagesToggleClicked() {
        activeSection = .timeline
        let canUseCages = !(effectiveDualBottomGridTimelineModel?.isSelection ?? true)
        isDualBottomGridCageViewEnabled = canUseCages ? !isDualBottomGridCageViewEnabled : false
        refreshDualBottomGrid()
    }

    @objc private func onDualBottomGridScaleChanged(_ sender: VisionSlider) {
        dualBottomGridView.cardScale = CGFloat(sender.doubleValue)
    }

    private func refreshDualBottomGridInfo() {
        if dualBottomGridView.isShowingCageGrid {
            let slots = dualBottomGridView.currentCageSlots
            let occupied = slots.filter { $0.clip != nil }.count
            dualBottomGridInfoLabel.stringValue = "\(occupied)/\(slots.count) gabbie piene"
            return
        }
        guard let gridTL = effectiveDualBottomGridTimelineModel else {
            dualBottomGridInfoLabel.stringValue = ""
            return
        }
        let trackIdx = min(dualBottomGridView.selectedTrackIndex, max(0, gridTL.videoTracks.count - 1))
        let count = trackIdx < gridTL.videoTracks.count ? gridTL.videoTracks[trackIdx].clips.count : 0
        dualBottomGridInfoLabel.stringValue = "\(count) clip"
    }

    private func refreshDualBottomGrid() {
        guard let gridTL = effectiveDualBottomGridTimelineModel else { return }
        if gridTL.isSelection && isDualBottomGridCageViewEnabled {
            isDualBottomGridCageViewEnabled = false
        }

        dualBottomGridLinkBtn.isToggleActive = isDualBottomGridLinked
        dualBottomGridTimelinePillBtn.configure(
            name: gridTL.name,
            isSelection: gridTL.isSelection,
            isCompare: gridTL.isTemporaryCompare,
            showDropdownIndicator: true
        )

        if dualBottomGridView.selectedTrackIndex >= gridTL.videoTracks.count {
            dualBottomGridView.selectedTrackIndex = max(0, gridTL.videoTracks.count - 1)
        }
        dualBottomGridTrackPopUp.setItems(gridTL.videoTracks.map { $0.name })
        if gridTL.videoTracks.count > dualBottomGridView.selectedTrackIndex {
            dualBottomGridTrackPopUp.selectItem(at: dualBottomGridView.selectedTrackIndex)
        }

        dualBottomGridCagesBtn.isEnabled = !gridTL.isSelection
        dualBottomGridCagesBtn.isToggleActive = isDualBottomGridCageViewEnabled && !gridTL.isSelection
        dualBottomGridView.isCageViewActive = isDualBottomGridCageViewEnabled && !gridTL.isSelection
        dualBottomGridView.timelineModel = gridTL
        dualBottomGridView.reloadData()
        dualBottomGridView.updateLayoutForCurrentWidth()
        refreshDualBottomGridInfo()
    }

    private func switchWorkspaceMode(to mode: AudioInspectorViewController.WorkspaceMode) {
        guard workspaceMode != mode else { return }
        let prevMode = workspaceMode
        workspaceMode = mode

        if mode == .colore {
            savedInspectorVisibleBeforeColore = isInspectorVisible
            if isTimelineGridExpanded {
                didToggleTimelineGridExpanded(false)
            }
            mediaPoolVC.forceAllowCrossTimelineDragOut = false
            mediaPoolVC.view.isHidden = true
            timelineVC.view.isHidden = true
            dualBottomGridContainer.isHidden = true
            coloreGridContainer.isHidden = false
            coloreGridView.timelineModel = timelineModel
            coloreGridView.reloadData()

            audioInspectorVC.setWorkspaceMode(.colore)
            isInspectorVisible = true
            inspectorBtn.isToggleActive = true
            playerVC.setInspectorToggleActive(true)
            audioInspectorVC.view.isHidden = false
            inspectorWidthConstraint?.constant = 286
        } else {
            mediaPoolVC.view.isHidden = false
            coloreGridContainer.isHidden = true
            timelineVC.view.isHidden = isBottomTimelineGridVisible
            dualBottomGridContainer.isHidden = !isBottomTimelineGridVisible
            mediaPoolVC.forceAllowCrossTimelineDragOut = isBottomTimelineGridVisible
            if isBottomTimelineGridVisible {
                refreshDualBottomGrid()
            }

            audioInspectorVC.setWorkspaceMode(.montaggio)
            if prevMode == .colore {
                setAudioInspectorVisible(savedInspectorVisibleBeforeColore)
            }
            let totalW = topSplit.bounds.width
            if totalW > 560 {
                let targetX = max(260, min(totalW - 300 - topSplit.dividerThickness, totalW * savedNormalTopSplitRatio))
                topSplit.setPosition(targetX, ofDividerAt: 0)
            }
        }
        view.layoutSubtreeIfNeeded()
        updateActiveTimelinePill()
    }

    private func updateActiveTimelinePill() {
        montaggioModeBtn.isAccentActive = (workspaceMode == .montaggio)
        coloreModeBtn.isAccentActive = (workspaceMode == .colore)
        if timelineModel.isTemporaryCompare {
            activeModePill.isHidden = false
            activeModePill.layer?.backgroundColor = NSColor.systemYellow.withAlphaComponent(0.16).cgColor
            activeModePill.layer?.borderColor = NSColor.systemYellow.withAlphaComponent(0.45).cgColor
            activeModeLabel.textColor = .systemYellow
            activeModeLabel.stringValue = "Confronto (Temp)"
        } else {
            activeModePill.isHidden = true
        }
    }

    private func moveSelectedClipsVertically(ids: Set<UUID>, isMovingUp: Bool) {
        guard !ids.isEmpty else { return }
        var moves: [(id: UUID, toTrack: Int, isVideo: Bool, newStartTime: CMTime)] = []
        var anyBlocked = false

        for track in timelineModel.videoTracks {
            for clip in track.clips where ids.contains(clip.id) {
                guard !track.isLocked && !clip.isEffectivelyLocked else {
                    anyBlocked = true
                    continue
                }
                let targetTrack = isMovingUp ? (clip.trackIndex + 1) : (clip.trackIndex - 1)
                guard targetTrack >= 0 && targetTrack < timelineModel.maxVideoTracks else { return }
                timelineModel.ensureVideoTrack(id: targetTrack)
                guard !timelineModel.videoTracks[targetTrack].isLocked else {
                    DebugLogger.shared.log("Traccia di destinazione V\(targetTrack + 1) bloccata 🔒. Spostamento impedito.", level: .warning)
                    return
                }
                moves.append((id: clip.id, toTrack: targetTrack, isVideo: true, newStartTime: clip.timelineStart))
            }
        }

        for track in timelineModel.audioTracks {
            for clip in track.clips where ids.contains(clip.id) {
                guard !track.isLocked && !clip.isEffectivelyLocked else {
                    anyBlocked = true
                    continue
                }
                let targetTrack = isMovingUp ? (clip.trackIndex - 1) : (clip.trackIndex + 1)
                guard targetTrack >= 0 && targetTrack < timelineModel.maxAudioTracks else { return }
                timelineModel.ensureAudioTrack(id: targetTrack)
                guard !timelineModel.audioTracks[targetTrack].isLocked else {
                    DebugLogger.shared.log("Traccia di destinazione A\(targetTrack + 1) bloccata 🔒. Spostamento impedito.", level: .warning)
                    return
                }
                moves.append((id: clip.id, toTrack: targetTrack, isVideo: false, newStartTime: clip.timelineStart))
            }
        }

        if anyBlocked && moves.isEmpty {
            DebugLogger.shared.log("Clip o traccia bloccata 🔒. Spostamento impedito.", level: .warning)
            return
        }
        guard !moves.isEmpty else { return }
        if moves.count == 1, let only = moves.first {
            timelineModel.commitMoveClip(id: only.id, toTrack: only.toTrack, isVideo: only.isVideo)
            let prefix = only.isVideo ? "V" : "A"
            commitTimelineEdit(title: "Sposta Clip su \(prefix)\(only.toTrack + 1)", preserveSelection: true)
        } else {
            timelineModel.commitMoveClips(moves)
            commitTimelineEdit(title: "Sposta \(moves.count) Clip tra tracce", preserveSelection: true)
        }
    }

    private var lastKnownAvailabilityByMediaId: [UUID: Bool] = [:]

    private func refreshDiskAvailabilityStatus() {
        var changed = false
        for item in mediaPoolVC.mediaItems {
            let avail = item.isMediaAvailableOnDisk
            if (lastKnownAvailabilityByMediaId[item.id] ?? true) != avail {
                changed = true
            }
            lastKnownAvailabilityByMediaId[item.id] = avail
        }
        if changed {
            mediaPoolVC.refreshMediaPoolDisplay()
            timelineVC.reloadTimelineUI()
            rebuildComposition(preserveVisualSnapshot: true)
        }
    }

    @objc public func toggleAudioInspector() {
        if workspaceMode == .colore {
            setAudioInspectorVisible(true)
            return
        }
        setAudioInspectorVisible(!isInspectorVisible)
    }

    private func setAudioInspectorVisible(_ visible: Bool) {
        isInspectorVisible = visible
        inspectorBtn.isToggleActive = visible
        playerVC.setInspectorToggleActive(visible)
        audioInspectorVC.view.isHidden = !visible
        inspectorWidthConstraint?.constant = visible ? (workspaceMode == .colore ? 286 : 268) : 0
        if visible {
            audioInspectorVC.timelineModel = timelineModel
            audioInspectorVC.refreshFromModel()
        }
        view.layoutSubtreeIfNeeded()
    }

    private func commitTimelineEdit(title: String, rebuild: Bool = true, preserveSelection: Bool = false) {
        if timelineModel.isSelectionFollowsPlayhead && !preserveSelection {
            timelineModel.updateSelectionAtPlayhead(time: playbackController.currentTime)
        }
        timelineVC.reloadTimelineUI()
        mediaPoolVC.refreshTimelineGrid()
        if workspaceMode == .colore {
            coloreGridView.reloadData()
        } else if isBottomTimelineGridVisible {
            refreshDualBottomGrid()
        }
        if !timelineModel.selectedClipIds.isEmpty {
            let selVideos = timelineModel.videoTracks.flatMap(\.clips).filter { timelineModel.selectedClipIds.contains($0.id) }
            if !selVideos.isEmpty {
                VideoStabilizationEngine.shared.ensureCacheExtendedForEditedClips(selVideos)
            }
        }
        audioInspectorVC.refreshFromModel()
        if rebuild {
            rebuildComposition()
        }
        if !timelineModel.isTemporaryCompare {
            HistoryManager.shared.record(title: title, project: EditorProject.shared, mediaItems: mediaPoolVC.mediaItems)
        }
    }

    public func didActivateSection(_ section: FocusedSection) {
        self.activeSection = section
    }

    private var playheadAutosaveWorkItem: DispatchWorkItem?

    private func schedulePlayheadAutosave() {
        guard !timelineModel.isTemporaryCompare else { return }
        playheadAutosaveWorkItem?.cancel()
        let item = DispatchWorkItem { [weak self] in
            guard let self = self else { return }
            DebugLogger.shared.measure("autosave.playhead", thresholdMs: 25.0) {
                ProjectDatabase.shared.scheduleRealtimeAutosave(project: EditorProject.shared, mediaItems: self.mediaPoolVC.mediaItems)
            }
        }
        playheadAutosaveWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8, execute: item)
    }

    public func saveCurrentStateImmediately() {
        if !timelineModel.isTemporaryCompare {
            timelineModel.playheadSeconds = max(0.0, CMTimeGetSeconds(playbackController.accurateCurrentTime))
        }
        let doc = ProjectDocumentData(project: EditorProject.shared, mediaItems: mediaPoolVC.mediaItems)
        ProjectDatabase.shared.saveDocumentImmediately(doc)
        _ = ProjectBackupManager.shared.createBackupIfNeeded(
            document: doc,
            reason: "Chiusura app",
            synchronous: true
        )
    }

    @objc public func saveProjectWithFeedback() {
        saveCurrentStateImmediately()
        let timeStr = Self.autosaveTimeFormatter.string(from: Date())
        autosaveStatusLabel.stringValue = "● Salvato (\(timeStr))"
        autosaveStatusLabel.textColor = NSColor.systemGreen.withAlphaComponent(0.95)
        DebugLogger.shared.log("Progetto salvato manualmente (⌘S) alle \(timeStr).", level: .info)
    }

    public func enterTemporaryCompareTimeline(_ compareTL: TimelineModel) {
        if !self.timelineModel.isTemporaryCompare {
            self.timelineModel.playheadSeconds = max(0.0, CMTimeGetSeconds(playbackController.accurateCurrentTime))
            self.savedTimelineBeforeCompare = self.timelineModel
        }
        self.timelineModel = compareTL
        self.activeSection = .timeline
        self.playbackController.setPlayheadForPendingReload(.zero)
        self.timelineVC.switchModel(compareTL)
        self.mediaPoolVC.timelineModel = compareTL
        self.syncHybridViewerAndInspector(for: compareTL)
        self.mediaPoolVC.refreshTimelineGrid()
        self.updateActiveTimelinePill()
        self.rebuildComposition(preserveVisualSnapshot: false)
        let clipCount = compareTL.videoTracks.first?.clips.count ?? 0
        DebugLogger.shared.log("Modalità Confronta aperta (temporanea, non salvata): \(clipCount) spezzoni in '\(compareTL.name)'.", level: .info)
    }

    public func exitTemporaryCompareTimeline() {
        let target = savedTimelineBeforeCompare ?? EditorProject.shared.activeTimeline
        savedTimelineBeforeCompare = nil
        didSwitchActiveTimeline(to: target)
        DebugLogger.shared.log("Modalità Confronta chiusa: ritorno a '\(target.name)'.", level: .info)
    }

    public func didSwitchActiveTimeline(to timeline: TimelineModel) {
        let isSwitchingTimeline = (timeline.id != self.timelineModel.id)
        if !self.timelineModel.isTemporaryCompare {
            self.timelineModel.playheadSeconds = max(0.0, CMTimeGetSeconds(playbackController.accurateCurrentTime))
        }
        if isSwitchingTimeline && playbackController.isPlaying {
            playbackController.pause()
        }
        if !timeline.isTemporaryCompare {
            self.savedTimelineBeforeCompare = nil
            if let idx = EditorProject.shared.timelines.firstIndex(where: { $0.id == timeline.id }) {
                EditorProject.shared.activeTimelineIndex = idx
            }
        }
        self.timelineModel = timeline
        self.activeSection = .timeline
        let restoredTime = CMTime(seconds: max(0.0, timeline.playheadSeconds), preferredTimescale: 600)
        self.playbackController.setPlayheadForPendingReload(restoredTime)
        self.timelineVC.switchModel(timeline)
        self.mediaPoolVC.timelineModel = timeline
        self.coloreGridView.timelineModel = timeline
        if self.workspaceMode == .colore {
            self.coloreGridView.reloadData()
        } else if self.isBottomTimelineGridVisible {
            self.refreshDualBottomGrid()
        }
        self.audioInspectorVC.timelineModel = timeline
        self.syncHybridViewerAndInspector(for: timeline)
        if timeline.isAlbumMode {
            let blocks = timeline.albumFrameBlocks()
            let active = self.timelineVC.resolvedSelectedAlbumBlock() ?? blocks.first
            self.playerVC.showAlbumFrame(block: active, totalCount: blocks.count)
        } else {
            self.playerVC.hideAlbumFrame(timelineFormatSize: timeline.activeViewerDisplaySize)
        }
        self.mediaPoolVC.refreshTimelineGrid()
        self.updateActiveTimelinePill()
        self.rebuildComposition(preserveVisualSnapshot: false, explicitSeekTime: restoredTime)
        self.timelineVC.centerViewportOnPlayheadIfOutsideVisibleArea()
        DispatchQueue.main.async { [weak self] in
            self?.timelineVC.centerViewportOnPlayheadIfOutsideVisibleArea()
        }
        self.refreshSourcePreviewUsedRangesIfNeeded()
        self.triggerAudioCacheAudit()
        if !timeline.isTemporaryCompare {
            ProjectDatabase.shared.scheduleRealtimeAutosave(project: EditorProject.shared, mediaItems: mediaPoolVC.mediaItems)
        }
    }

    public func didRenameTimeline(_ timeline: TimelineModel) {
        if self.timelineModel.id == timeline.id {
            self.timelineVC.reloadTimelineUI()
            self.updateActiveTimelinePill()
        }
        self.mediaPoolVC.refreshTimelineGrid()
        HistoryManager.shared.record(title: "Rinomina Timeline", project: EditorProject.shared, mediaItems: mediaPoolVC.mediaItems)
        ProjectDatabase.shared.scheduleRealtimeAutosave(project: EditorProject.shared, mediaItems: mediaPoolVC.mediaItems)
    }

    public func didRenameProject(_ newName: String) {
        EditorProject.shared.projectName = newName
        self.view.window?.title = "Vision — \(newName)"
        HistoryManager.shared.record(title: "Rinomina Progetto", project: EditorProject.shared, mediaItems: mediaPoolVC.mediaItems)
        ProjectDatabase.shared.saveProjectImmediately(project: EditorProject.shared, mediaItems: mediaPoolVC.mediaItems)
    }

    public func didRenameMediaItem(_ item: MediaItem) {
        for tl in EditorProject.shared.timelines {
            for tIdx in 0..<tl.videoTracks.count {
                for cIdx in 0..<tl.videoTracks[tIdx].clips.count {
                    if tl.videoTracks[tIdx].clips[cIdx].mediaItem.id == item.id {
                        tl.videoTracks[tIdx].clips[cIdx].mediaItem.name = item.name
                    }
                }
            }
            for tIdx in 0..<tl.audioTracks.count {
                for cIdx in 0..<tl.audioTracks[tIdx].clips.count {
                    if tl.audioTracks[tIdx].clips[cIdx].mediaItem.id == item.id {
                        tl.audioTracks[tIdx].clips[cIdx].mediaItem.name = item.name
                    }
                }
            }
        }
        self.timelineVC.reloadTimelineUI()
        self.mediaPoolVC.refreshTimelineGrid()
        HistoryManager.shared.record(title: "Rinomina Clip", project: EditorProject.shared, mediaItems: mediaPoolVC.mediaItems)
        ProjectDatabase.shared.scheduleRealtimeAutosave(project: EditorProject.shared, mediaItems: mediaPoolVC.mediaItems)
    }

    public func didRelinkMediaItems(_ updatedItems: [MediaItem]) {
        guard !updatedItems.isEmpty else { return }
        let updatedById = Dictionary(uniqueKeysWithValues: updatedItems.map { ($0.id, $0) })

        func propagate(into timeline: TimelineModel) {
            for tIdx in 0..<timeline.videoTracks.count {
                for cIdx in 0..<timeline.videoTracks[tIdx].clips.count {
                    let clipId = timeline.videoTracks[tIdx].clips[cIdx].mediaItem.id
                    if let newItem = updatedById[clipId] {
                        timeline.videoTracks[tIdx].clips[cIdx].mediaItem = newItem
                        timeline.videoTracks[tIdx].clips[cIdx].isOrphan = false
                        let maxDur = max(0.05, CMTimeGetSeconds(newItem.duration))
                        let curIn = min(max(0.0, CMTimeGetSeconds(timeline.videoTracks[tIdx].clips[cIdx].sourceIn)), max(0.0, maxDur - 0.05))
                        let curOut = min(maxDur, max(curIn + 0.05, CMTimeGetSeconds(timeline.videoTracks[tIdx].clips[cIdx].sourceOut)))
                        if CMTimeGetSeconds(timeline.videoTracks[tIdx].clips[cIdx].sourceOut) > maxDur + 0.05 {
                            timeline.videoTracks[tIdx].clips[cIdx].sourceIn = CMTime(seconds: curIn, preferredTimescale: 600)
                            timeline.videoTracks[tIdx].clips[cIdx].sourceOut = CMTime(seconds: curOut, preferredTimescale: 600)
                        }
                    }
                }
            }
            for tIdx in 0..<timeline.audioTracks.count {
                for cIdx in 0..<timeline.audioTracks[tIdx].clips.count {
                    let clipId = timeline.audioTracks[tIdx].clips[cIdx].mediaItem.id
                    if let newItem = updatedById[clipId] {
                        timeline.audioTracks[tIdx].clips[cIdx].mediaItem = newItem
                        timeline.audioTracks[tIdx].clips[cIdx].isOrphan = false
                        let maxDur = max(0.05, CMTimeGetSeconds(newItem.duration))
                        let curIn = min(max(0.0, CMTimeGetSeconds(timeline.audioTracks[tIdx].clips[cIdx].sourceIn)), max(0.0, maxDur - 0.05))
                        let curOut = min(maxDur, max(curIn + 0.05, CMTimeGetSeconds(timeline.audioTracks[tIdx].clips[cIdx].sourceOut)))
                        if CMTimeGetSeconds(timeline.audioTracks[tIdx].clips[cIdx].sourceOut) > maxDur + 0.05 {
                            timeline.audioTracks[tIdx].clips[cIdx].sourceIn = CMTime(seconds: curIn, preferredTimescale: 600)
                            timeline.audioTracks[tIdx].clips[cIdx].sourceOut = CMTime(seconds: curOut, preferredTimescale: 600)
                        }
                    }
                }
            }
        }

        for tl in EditorProject.shared.timelines {
            propagate(into: tl)
        }
        if timelineModel.isTemporaryCompare {
            propagate(into: timelineModel)
        }

        self.timelineVC.reloadTimelineUI()
        self.mediaPoolVC.refreshTimelineGrid()
        self.mediaPoolVC.refreshMediaPoolDisplay()
        self.playerVC.updateProxyUI()
        self.rebuildComposition(preserveVisualSnapshot: false)
        self.refreshSourcePreviewUsedRangesIfNeeded()
        HistoryManager.shared.record(title: "Ricollega Clip", project: EditorProject.shared, mediaItems: mediaPoolVC.mediaItems)
        ProjectDatabase.shared.scheduleRealtimeAutosave(project: EditorProject.shared, mediaItems: mediaPoolVC.mediaItems)
    }

    public func didImportTimelinesFromXML(_ timelines: [TimelineModel]) {
        guard !timelines.isEmpty else { return }
        EditorProject.shared.timelines.append(contentsOf: timelines)
        let firstIdx = EditorProject.shared.timelines.count - timelines.count
        EditorProject.shared.activeTimelineIndex = firstIdx
        let firstTL = EditorProject.shared.timelines[firstIdx]
        mediaPoolVC.refreshMediaPoolDisplay()
        didSwitchActiveTimeline(to: firstTL)
        HistoryManager.shared.record(title: "Importa XML", project: EditorProject.shared, mediaItems: mediaPoolVC.mediaItems)
        ProjectDatabase.shared.scheduleRealtimeAutosave(project: EditorProject.shared, mediaItems: mediaPoolVC.mediaItems)
    }

    public func didSelectAddClipToTimeline(_ item: MediaItem) {
        timelineModel.appendClip(mediaItem: item)
        commitTimelineEdit(title: "Aggiungi Clip in Timeline")
    }

    public func didSelectMediaItemForSourcePreview(_ item: MediaItem) {
        if playbackController.isPlaying {
            playbackController.togglePlayPause()
        }
        let ranges = usedSourceRanges(forMediaId: item.id, in: timelineModel)
        playerVC.showSourcePreview(item: item, usedRangesInTimeline: ranges)
    }

    public func didSelectMusicTrackForSourcePreview(_ track: MusicLibraryTrack) {
        if playbackController.isPlaying {
            playbackController.togglePlayPause()
        }
        let knownDur = (track.durationSeconds ?? 0) > 0.05 ? track.durationSeconds! : 1.0
        let cover = ThumbnailCache.shared.artworkThumbnail(for: track.url)
        let previewItem = MediaItem(
            id: track.stableUUID,
            url: track.url,
            name: track.displayTitle,
            duration: CMTime(seconds: knownDur, preferredTimescale: 600),
            resolution: .zero,
            frameRate: 0,
            hasVideo: false,
            hasAudio: true,
            videoCodec: "Audio",
            audioTrackCount: 1,
            thumbnail: cover
        )
        var metaParts: [String] = []
        if let artist = track.artist, !artist.isEmpty { metaParts.append(artist) }
        if let album = track.album, !album.isEmpty { metaParts.append(album) }
        let ext = track.url.pathExtension.uppercased()
        if !ext.isEmpty { metaParts.append(ext) }
        if (track.durationSeconds ?? 0) > 0.05 { metaParts.append(track.formattedDuration) }
        let subtitle = metaParts.joined(separator: " • ")

        let ranges = usedSourceRangesForURL(track.url, mediaId: track.stableUUID, in: timelineModel)
        playerVC.showSourcePreview(
            item: previewItem,
            usedRangesInTimeline: ranges,
            audioSubtitle: subtitle.isEmpty ? track.name : subtitle,
            isMusicLibrary: true
        )

        if track.durationSeconds == nil {
            let trackId = track.stableUUID
            let url = track.url
            Task { @MainActor [weak self] in
                let sec = await Task.detached(priority: .userInitiated) { () -> Double in
                    let asset = AVURLAsset(url: url)
                    let cmDur = (try? await asset.load(.duration)) ?? .zero
                    return CMTimeGetSeconds(cmDur)
                }.value
                guard sec.isFinite, sec > 0.05 else { return }
                self?.playerVC.updateSourcePreviewDuration(sec, forMediaId: trackId)
            }
        }
    }

    private func usedSourceRangesForURL(_ url: URL, mediaId: UUID, in model: TimelineModel) -> [(start: Double, end: Double)] {
        let targetPath = url.standardizedFileURL.path
        var raw: [(start: Double, end: Double)] = []
        for track in model.audioTracks {
            for clip in track.clips where clip.mediaItem.id == mediaId || clip.mediaItem.url.standardizedFileURL.path == targetPath {
                let s = CMTimeGetSeconds(clip.sourceIn)
                let e = CMTimeGetSeconds(clip.sourceOut)
                if e > s + 0.005 { raw.append((s, e)) }
            }
        }
        guard !raw.isEmpty else { return [] }
        let sorted = raw.sorted { $0.start < $1.start }
        var merged: [(start: Double, end: Double)] = []
        for seg in sorted {
            if let last = merged.last, seg.start <= last.end + 0.01 {
                merged[merged.count - 1] = (last.start, max(last.end, seg.end))
            } else {
                merged.append(seg)
            }
        }
        return merged
    }

    private func refreshSourcePreviewUsedRangesIfNeeded() {
        guard playerVC.isSourcePreviewActive, let mId = playerVC.sourcePreviewMediaId else { return }
        let ranges = usedSourceRanges(forMediaId: mId, in: timelineModel)
        playerVC.updateSourceUsedRanges(ranges, forMediaId: mId)
    }

    private func usedSourceRanges(forMediaId mediaId: UUID, in model: TimelineModel) -> [(start: Double, end: Double)] {
        var raw: [(start: Double, end: Double)] = []
        for track in model.videoTracks {
            for clip in track.clips where clip.mediaItem.id == mediaId {
                let s = CMTimeGetSeconds(clip.sourceIn)
                let e = CMTimeGetSeconds(clip.sourceOut)
                if e > s + 0.005 { raw.append((s, e)) }
            }
        }
        for track in model.audioTracks {
            for clip in track.clips where clip.mediaItem.id == mediaId {
                let s = CMTimeGetSeconds(clip.sourceIn)
                let e = CMTimeGetSeconds(clip.sourceOut)
                if e > s + 0.005 { raw.append((s, e)) }
            }
        }
        guard !raw.isEmpty else { return [] }
        let sorted = raw.sorted { $0.start < $1.start }
        var merged: [(start: Double, end: Double)] = []
        for seg in sorted {
            if let last = merged.last, seg.start <= last.end + 0.01 {
                merged[merged.count - 1] = (last.start, max(last.end, seg.end))
            } else {
                merged.append(seg)
            }
        }
        return merged
    }

    public func didSelectAddClipsToTimeline(_ items: [MediaItem]) {
        guard !items.isEmpty else { return }
        for item in items {
            timelineModel.appendClip(mediaItem: item)
        }
        commitTimelineEdit(title: items.count > 1 ? "Aggiungi \(items.count) Clip in Timeline" : "Aggiungi Clip in Timeline")
    }

    public func didChangeMediaOrientation(_ item: MediaItem) {
        didChangeMediaOrientations([item])
    }

    public func didChangeMediaOrientations(_ items: [MediaItem]) {
        guard !items.isEmpty else { return }
        let byId = Dictionary(items.map { ($0.id, $0.orientation) }, uniquingKeysWith: { _, latest in latest })
        let byUrl = Dictionary(items.map { ($0.url, $0.orientation) }, uniquingKeysWith: { _, latest in latest })
        for tl in EditorProject.shared.timelines {
            for trackIdx in 0..<tl.videoTracks.count where !tl.videoTracks[trackIdx].isLocked {
                for clipIdx in 0..<tl.videoTracks[trackIdx].clips.count {
                    let clip = tl.videoTracks[trackIdx].clips[clipIdx]
                    if let newOrient = byId[clip.mediaItem.id] ?? byUrl[clip.mediaItem.url] {
                        tl.videoTracks[trackIdx].clips[clipIdx].orientation = newOrient
                    }
                }
            }
        }
        commitTimelineEdit(title: items.count > 1 ? "Orientamento \(items.count) Media" : "Orientamento Media")
    }

    public func didSelectSeekToClip(_ clip: TimelineClip) {
        if playerVC.isSourcePreviewActive {
            playerVC.hideSourcePreview()
        }
        timelineVC.preserveSelectionForNextSeek()
        playbackController.seek(to: clip.timelineStart, frameAccurate: true)
        timelineVC.reloadTimelineUI()
    }

    public func didChangeSelectionFromGrid() {
        timelineVC.reloadTimelineUI()
        audioInspectorVC.refreshFromModel()
    }

    private func isMediaPoolTableFocused() -> Bool {
        guard !mediaPoolVC.isTimelineGridVisible else { return false }
        if let responder = view.window?.firstResponder as? NSTableView,
           responder.isDescendant(of: mediaPoolVC.view) {
            return true
        }
        return false
    }

    private func stepToAdjacentFocalPoint(direction: Int) {
        let cur = timelineModel.isSmartFilterActive
            ? timelineModel.realTimelineTime(forDisplayedTime: playbackController.accurateCurrentTime)
            : playbackController.accurateCurrentTime
        guard let targetReal = timelineModel.adjacentFocalPoint(direction: direction, fromTime: cur) else { return }
        let targetDisplay = timelineModel.isSmartFilterActive
            ? timelineModel.displayedTime(forRealTime: targetReal)
            : targetReal
        playbackController.seek(to: targetDisplay, frameAccurate: true)
        if timelineModel.isSelectionFollowsPlayhead {
            timelineModel.updateSelectionAtPlayhead(time: targetDisplay)
        }
        timelineVC.reloadTimelineUI()
        audioInspectorVC.refreshFromModel()
    }

    private func selectAdjacentClipFromKeyboard(direction: Int) {
        guard let target = timelineModel.selectAdjacentClip(direction: direction, fromPlayhead: playbackController.accurateCurrentTime) else {
            return
        }
        timelineVC.preserveSelectionForNextSeek(duration: 0.6)
        playbackController.seek(to: target.displayStart, frameAccurate: true)
        timelineVC.reloadTimelineUI()
        timelineVC.centerViewportOnPlayheadIfOutsideVisibleArea()
        mediaPoolVC.scrollToSelectedTimelineClipIfVisible(target.clip.id)
        audioInspectorVC.refreshFromModel()
    }

    public func didReorderTimelineFromGrid() {
        commitTimelineEdit(title: "Riordina Timeline da Griglia", preserveSelection: true)
    }

    public func didSelectTimelineGridClipForPreview(_ clip: TimelineClip, in gridTimeline: TimelineModel) {
        playerVC.showGridTimelinePreview(timeline: gridTimeline, targetClip: clip)
    }

    private func performSmartRestore(from sourceTL: TimelineModel, targetClipIds: Set<UUID>) {
        guard !targetClipIds.isEmpty else { return }
        guard let parentTL = sourceTL.resolveLinkedParentSelection(in: EditorProject.shared.timelines) else {
            timelineVC.showWarningToast("Nessuna Selezione AI collegata trovata per '\(sourceTL.name)'")
            return
        }
        let res = TimelineModel.smartRestoreClips(clipIds: targetClipIds, from: sourceTL, into: parentTL)
        guard res.restoredCount > 0 else {
            timelineVC.showWarningToast(res.summary)
            return
        }
        if parentTL.id == timelineModel.id || sourceTL.id == timelineModel.id {
            rebuildComposition(preserveVisualSnapshot: false)
        }
        playerVC.refreshGridTimelinePreviewIfActive(timeline: sourceTL)
        timelineVC.reloadTimelineUI()
        mediaPoolVC.refreshTimelineGrid()
        mediaPoolVC.refreshMediaPoolDisplay()
        HistoryManager.shared.record(title: "Ripristina Scarto (⇧R)", project: EditorProject.shared, mediaItems: mediaPoolVC.mediaItems)
        updateHistoryNavButtons()
        ProjectDatabase.shared.scheduleRealtimeAutosave(project: EditorProject.shared, mediaItems: mediaPoolVC.mediaItems)
        EditorProject.shared.onProjectChanged?()
        timelineVC.showTransientNotice(res.summary, isSuccess: true)
        DebugLogger.shared.log("SmartRestore: \(res.summary)", level: .info)
    }

    public func didEditTimelineGridModel(_ gridTimeline: TimelineModel, actionTitle: String) {
        if gridTimeline.id == timelineModel.id {
            commitTimelineEdit(title: actionTitle, preserveSelection: true)
            return
        }
        playerVC.refreshGridTimelinePreviewIfActive(timeline: gridTimeline)
        mediaPoolVC.refreshTimelineGrid()
        if isBottomTimelineGridVisible {
            refreshDualBottomGrid()
        }
        if !gridTimeline.isTemporaryCompare {
            HistoryManager.shared.record(title: actionTitle, project: EditorProject.shared, mediaItems: mediaPoolVC.mediaItems)
            updateHistoryNavButtons()
        }
        ProjectDatabase.shared.scheduleRealtimeAutosave(project: EditorProject.shared, mediaItems: mediaPoolVC.mediaItems)
    }

    public func didDeleteMediaItemsFromPool(_ items: [MediaItem]) {
        playerVC.updateProxyUI()
        let title = items.count > 1 ? "Elimina \(items.count) Media dal Pool" : "Elimina Media dal Pool"
        commitTimelineEdit(title: title)
    }

    public func didDeleteTimelinesFromPool(activeChanged: Bool, deletedCount: Int) {
        let newActive = EditorProject.shared.activeTimeline
        if activeChanged || self.timelineModel.id != newActive.id {
            didSwitchActiveTimeline(to: newActive)
        } else {
            self.mediaPoolVC.refreshTimelineGrid()
        }
        let title = deletedCount > 1 ? "Elimina \(deletedCount) Timeline dal Pool" : "Elimina Timeline dal Pool"
        HistoryManager.shared.record(title: title, project: EditorProject.shared, mediaItems: mediaPoolVC.mediaItems)
        updateHistoryNavButtons()
        ProjectDatabase.shared.scheduleRealtimeAutosave(project: EditorProject.shared, mediaItems: mediaPoolVC.mediaItems)
    }

    private func syncHybridViewerAndInspector(for targetTimeline: TimelineModel? = nil) {
        let tl = targetTimeline ?? timelineModel
        playerVC.configureHybridMode(
            isHybrid: tl.isHybridMode,
            primaryFormat: tl.format,
            secondaryFormat: tl.effectiveSecondaryFormat,
            viewerMode: tl.hybridViewerMode,
            activeEditingSlot: tl.activeEditingSlot
        )
        audioInspectorVC.refreshFromModel()
    }

    public func didUpdateTimelineFormat(_ timeline: TimelineModel) {
        if timeline.id == timelineModel.id {
            playbackController.fps = Double(timeline.format.fps > 1 ? timeline.format.fps : 25.0)
            syncHybridViewerAndInspector(for: timeline)
            timelineVC.reloadTimelineUI()
            rebuildComposition()
            let nonConf = timeline.nonConformantFrameRateClips()
            if !nonConf.isEmpty {
                let tlFps = TimelineModel.formatFPSLabel(timeline.format.fps)
                timelineVC.showWarningToast("\(nonConf.count) clip non conformi alla timeline a \(tlFps)fps")
                DebugLogger.shared.log("⚠ Timeline impostata a \(tlFps)fps: rilevate \(nonConf.count) clip con framerate non conforme.", level: .warning)
            }
        }
        HistoryManager.shared.record(title: "Impostazioni Timeline", project: EditorProject.shared, mediaItems: mediaPoolVC.mediaItems)
        updateHistoryNavButtons()
        ProjectDatabase.shared.scheduleRealtimeAutosave(project: EditorProject.shared, mediaItems: mediaPoolVC.mediaItems)
    }

    public func didRequestExportTimelineToVideo(_ timeline: TimelineModel) {
        exportTimelineToVideo(timeline)
    }

    public func exportActiveTimelineToVideo() {
        exportTimelineToVideo(timelineModel)
    }

    public func exportTimelineToVideo(_ timeline: TimelineModel) {
        if playbackController.isPlaying {
            playbackController.pause()
        }
        let dialog = VideoExportDialog(timeline: timeline, parentWindow: view.window)
        dialog.showWindow(nil)
    }

    public func didRequestExportTimelineToFCPXML(_ timeline: TimelineModel) {
        exportTimelineToFCPXML(timeline)
    }

    public func exportActiveTimelineToFCPXML() {
        exportTimelineToFCPXML(timelineModel)
    }

    public func exportTimelineToFCPXML(_ timeline: TimelineModel) {
        let savePanel = NSSavePanel()
        savePanel.title = "Esporta Final Cut Pro XML"
        savePanel.prompt = "Esporta"
        savePanel.canCreateDirectories = true
        savePanel.allowsOtherFileTypes = true
        let exportModel = timeline.materializedForExport()
        let safeBaseName = exportModel.name
            .replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: ":", with: "-")
        savePanel.nameFieldStringValue = "\(safeBaseName).fcpxmld"

        let isHybrid = timeline.isHybridMode
        let accHeight: CGFloat = isHybrid ? 74 : 38
        let accView = NSView(frame: NSRect(x: 0, y: 0, width: 360, height: accHeight))
        let fmtLabel = NSTextField(labelWithString: "Formato:")
        fmtLabel.font = VisionFont.ui(size: 12, weight: .medium)
        fmtLabel.translatesAutoresizingMaskIntoConstraints = false
        let fmtDropdown = VisionDropdownButton()
        fmtDropdown.translatesAutoresizingMaskIntoConstraints = false
        fmtDropdown.addItem(withTitle: "Bundle .fcpxmld (Final Cut Pro / Resolve)")
        fmtDropdown.addItem(withTitle: "File XML singolo (.fcpxml)")
        fmtDropdown.selectItem(at: 0)
        fmtDropdown.onSelectionChanged = { [weak savePanel] idx, _ in
            guard let savePanel = savePanel else { return }
            let cur = (savePanel.nameFieldStringValue as NSString).deletingPathExtension
            let cleanBase = cur.isEmpty ? safeBaseName : cur
            savePanel.nameFieldStringValue = idx == 0 ? "\(cleanBase).fcpxmld" : "\(cleanBase).fcpxml"
        }
        accView.addSubview(fmtLabel)
        accView.addSubview(fmtDropdown)

        var hybridDropdown: VisionDropdownButton? = nil
        if isHybrid {
            let pSize = timeline.format(for: .primary).size
            let sSize = timeline.format(for: .secondary).size
            let resLabel = NSTextField(labelWithString: "Risoluzione:")
            resLabel.font = VisionFont.ui(size: 12, weight: .medium)
            resLabel.translatesAutoresizingMaskIntoConstraints = false
            let rDrop = VisionDropdownButton()
            rDrop.translatesAutoresizingMaskIntoConstraints = false
            rDrop.addItem(withTitle: "Entrambe (R1 + R2)")
            rDrop.addItem(withTitle: "Solo R1 (\(Int(pSize.width))×\(Int(pSize.height)))")
            rDrop.addItem(withTitle: "Solo R2 (\(Int(sSize.width))×\(Int(sSize.height)))")
            rDrop.selectItem(at: 0)
            accView.addSubview(resLabel)
            accView.addSubview(rDrop)
            hybridDropdown = rDrop

            NSLayoutConstraint.activate([
                fmtLabel.leadingAnchor.constraint(equalTo: accView.leadingAnchor, constant: 12),
                fmtLabel.topAnchor.constraint(equalTo: accView.topAnchor, constant: 12),
                fmtLabel.widthAnchor.constraint(equalToConstant: 78),
                fmtDropdown.leadingAnchor.constraint(equalTo: fmtLabel.trailingAnchor, constant: 8),
                fmtDropdown.trailingAnchor.constraint(equalTo: accView.trailingAnchor, constant: -12),
                fmtDropdown.centerYAnchor.constraint(equalTo: fmtLabel.centerYAnchor),

                resLabel.leadingAnchor.constraint(equalTo: accView.leadingAnchor, constant: 12),
                resLabel.topAnchor.constraint(equalTo: fmtLabel.bottomAnchor, constant: 14),
                resLabel.widthAnchor.constraint(equalToConstant: 78),
                rDrop.leadingAnchor.constraint(equalTo: resLabel.trailingAnchor, constant: 8),
                rDrop.trailingAnchor.constraint(equalTo: accView.trailingAnchor, constant: -12),
                rDrop.centerYAnchor.constraint(equalTo: resLabel.centerYAnchor)
            ])
        } else {
            NSLayoutConstraint.activate([
                fmtLabel.leadingAnchor.constraint(equalTo: accView.leadingAnchor, constant: 12),
                fmtLabel.centerYAnchor.constraint(equalTo: accView.centerYAnchor),
                fmtDropdown.leadingAnchor.constraint(equalTo: fmtLabel.trailingAnchor, constant: 10),
                fmtDropdown.trailingAnchor.constraint(equalTo: accView.trailingAnchor, constant: -12),
                fmtDropdown.centerYAnchor.constraint(equalTo: accView.centerYAnchor)
            ])
        }
        savePanel.accessoryView = accView

        let runSave: (NSApplication.ModalResponse) -> Void = { [weak self] resp in
            guard resp == .OK, var targetURL = savePanel.url else { return }
            let isSingleXML = (fmtDropdown.selectedIndex == 1)
            let targetExt = isSingleXML ? "fcpxml" : "fcpxmld"
            let curExt = targetURL.pathExtension.lowercased()
            if isSingleXML && curExt != "fcpxml" && curExt != "xml" {
                targetURL = targetURL.deletingPathExtension().appendingPathExtension(targetExt)
            } else if !isSingleXML && curExt != "fcpxmld" {
                targetURL = targetURL.deletingPathExtension().appendingPathExtension(targetExt)
            }

            do {
                var exportedURLs: [URL] = []
                if isHybrid {
                    let choice = hybridDropdown?.selectedIndex ?? 0
                    let parentDir = targetURL.deletingLastPathComponent()
                    let stem = targetURL.deletingPathExtension().lastPathComponent
                    let ext = targetURL.pathExtension.isEmpty ? targetExt : targetURL.pathExtension
                    let pSize = timeline.format(for: .primary).size
                    let sSize = timeline.format(for: .secondary).size
                    if choice == 0 {
                        let urlR1 = parentDir.appendingPathComponent("\(stem)_R1_\(Int(pSize.width))x\(Int(pSize.height))").appendingPathExtension(ext)
                        let urlR2 = parentDir.appendingPathComponent("\(stem)_R2_\(Int(sSize.width))x\(Int(sSize.height))").appendingPathExtension(ext)
                        exportedURLs.append(try FCPXMLExporter.exportTimeline(timeline, to: urlR1, eventName: EditorProject.shared.projectName, slot: .primary))
                        exportedURLs.append(try FCPXMLExporter.exportTimeline(timeline, to: urlR2, eventName: EditorProject.shared.projectName, slot: .secondary))
                    } else if choice == 1 {
                        exportedURLs.append(try FCPXMLExporter.exportTimeline(timeline, to: targetURL, eventName: EditorProject.shared.projectName, slot: .primary))
                    } else {
                        exportedURLs.append(try FCPXMLExporter.exportTimeline(timeline, to: targetURL, eventName: EditorProject.shared.projectName, slot: .secondary))
                    }
                } else {
                    exportedURLs.append(try FCPXMLExporter.exportTimeline(timeline, to: targetURL, eventName: EditorProject.shared.projectName, slot: .primary))
                }

                let alert = NSAlert()
                alert.messageText = "Esportazione completata"
                let pathsList = exportedURLs.map(\.path).joined(separator: "\n")
                alert.informativeText = "Timeline '\(timeline.name)' esportata nel formato Final Cut Pro XML in:\n\(pathsList)"
                alert.addButton(withTitle: "Mostra nel Finder")
                alert.addButton(withTitle: "OK")
                let alertResp = alert.runModal()
                if alertResp == .alertFirstButtonReturn {
                    NSWorkspace.shared.activateFileViewerSelecting(exportedURLs)
                }
            } catch {
                let errAlert = NSAlert()
                errAlert.alertStyle = .warning
                errAlert.messageText = "Errore durante l'esportazione FCPXML"
                errAlert.informativeText = error.localizedDescription
                errAlert.runModal()
                let _ = self
            }
        }

        if let win = view.window {
            savePanel.beginSheetModal(for: win, completionHandler: runSave)
        } else {
            runSave(savePanel.runModal())
        }
    }

    public func sendActiveTimelineToDaVinciResolve() {
        let targetTimeline = self.timelineModel

        var hybridTarget: HybridExportTarget = .primary
        if targetTimeline.isHybridMode && !targetTimeline.isAlbumMode {
            let pSize = targetTimeline.format(for: .primary).size
            let sSize = targetTimeline.format(for: .secondary).size
            let picker = NSAlert()
            picker.messageText = "Invia Timeline Ibrida a DaVinci Resolve"
            picker.informativeText = "Scegli quali risoluzioni creare nel progetto DaVinci Resolve aperto per '\(targetTimeline.name)':"
            picker.addButton(withTitle: "Entrambe (R1 + R2)")
            picker.addButton(withTitle: "Solo R1 (\(Int(pSize.width))×\(Int(pSize.height)))")
            picker.addButton(withTitle: "Solo R2 (\(Int(sSize.width))×\(Int(sSize.height)))")
            picker.addButton(withTitle: "Annulla")
            let resp = picker.runModal()
            switch resp {
            case .alertFirstButtonReturn: hybridTarget = .both
            case .alertSecondButtonReturn: hybridTarget = .primary
            case .alertThirdButtonReturn: hybridTarget = .secondary
            default: return
            }
        }

        let modeDesc = targetTimeline.isAlbumMode
            ? "Modalità Album (1 frame per scatto)"
            : (targetTimeline.isSmartFilterActive ? "Selezione filtrata" : (targetTimeline.isSelection ? "Selezione" : "Timeline"))
        DebugLogger.shared.log("Invio '\(targetTimeline.name)' (\(modeDesc)) a DaVinci Resolve...", level: .info)

        Task {
            do {
                let results: [DaVinciResolveBridge.SendResult]
                if targetTimeline.isHybridMode && !targetTimeline.isAlbumMode {
                    results = try await DaVinciResolveBridge.sendHybridTimelineToResolve(targetTimeline, target: hybridTarget)
                } else {
                    results = [try await DaVinciResolveBridge.sendTimelineToResolve(targetTimeline)]
                }

                await MainActor.run {
                    guard let first = results.first else { return }
                    var detailsLines: [String] = []
                    for result in results {
                        let kindNote = result.isAlbumMode
                            ? "\(result.clipCount) scatti (1 frame ciascuno)"
                            : "\(result.clipCount) clip"
                        let colorLog = result.colorNote.map { " | \($0)" } ?? ""
                        DebugLogger.shared.log(
                            "Timeline '\(result.timelineName)' creata nel progetto DaVinci Resolve '\(result.projectName)' (\(kindNote))\(colorLog).",
                            level: .info
                        )
                        let colorDetail = result.colorNote.map { "\n  • Dettagli: \($0)" } ?? ""
                        detailsLines.append("• Timeline: \(result.timelineName) (\(kindNote))\(colorDetail)")
                    }
                    let alert = NSAlert()
                    alert.messageText = "Inviato a DaVinci Resolve"
                    let header = results.count > 1 ? "Nuove timeline create nel progetto aperto:" : "Nuova timeline creata nel progetto aperto:"
                    alert.informativeText = "\(header)\n\n• Progetto Resolve: \(first.projectName)\n• Metodo: \(first.methodUsed)\n\(detailsLines.joined(separator: "\n"))"
                    alert.addButton(withTitle: "Apri DaVinci Resolve")
                    alert.addButton(withTitle: "OK")
                    let resp = alert.runModal()
                    if resp == .alertFirstButtonReturn {
                        if let resolveApp = NSRunningApplication.runningApplications(withBundleIdentifier: "com.blackmagic-design.DaVinciResolve").first {
                            resolveApp.activate(options: [.activateAllWindows])
                        } else {
                            let appURL = URL(fileURLWithPath: "/Applications/DaVinci Resolve/DaVinci Resolve.app")
                            NSWorkspace.shared.openApplication(at: appURL, configuration: NSWorkspace.OpenConfiguration())
                        }
                    }
                }
            } catch {
                await MainActor.run {
                    DebugLogger.shared.log("Errore invio a DaVinci Resolve: \(error.localizedDescription)", level: .error)
                    let errAlert = NSAlert()
                    errAlert.alertStyle = .warning
                    errAlert.messageText = "Invio a DaVinci Resolve non riuscito"
                    errAlert.informativeText = error.localizedDescription
                    errAlert.runModal()
                }
            }
        }
    }

    private func rebuildComposition(preserveVisualSnapshot: Bool = true, explicitSeekTime: CMTime? = nil) {
        let wasPlaying = playbackController.isPlaying
        let savedPlayhead = explicitSeekTime ?? playbackController.accurateCurrentTime
        rebuildTask?.cancel()

        let playbackModel = timelineModel.isSmartFilterActive ? timelineModel.compactedFilteredModel() : timelineModel
        let totalDur = playbackModel.totalDuration
        if CMTimeCompare(totalDur, .zero) <= 0 {
            playbackController.clear(preserveCurrentTime: timelineModel.isSmartFilterActive)
            playerVC.updateTimeDisplay()
            return
        }

        rebuildTask = Task {
            do {
                let playerItem = try await CompositionEngine.shared.createPlayerItem(from: playbackModel)
                if Task.isCancelled { return }
                let targetFPS = playbackModel.format.fps > 1 ? playbackModel.format.fps : 25.0

                var holdCGImage: CGImage? = nil
                if preserveVisualSnapshot, let item = playerItem {
                    let asset = item.asset
                    let vComp = item.videoComposition
                    let frameDur = CMTime(seconds: 1.0 / Double(max(1.0, targetFPS)), preferredTimescale: 600)
                    let clampMax = max(.zero, CMTimeSubtract(totalDur, frameDur))
                    let queryTime = CMTimeClampToRange(savedPlayhead, range: CMTimeRange(start: .zero, duration: clampMax))
                    holdCGImage = await Task.detached(priority: .userInitiated) {
                        let gen = AVAssetImageGenerator(asset: asset)
                        gen.videoComposition = vComp
                        gen.appliesPreferredTrackTransform = true
                        gen.requestedTimeToleranceBefore = .zero
                        gen.requestedTimeToleranceAfter = .zero
                        gen.maximumSize = CGSize(width: 1280, height: 720)
                        return try? gen.copyCGImage(at: queryTime, actualTime: nil)
                    }.value
                }
                if Task.isCancelled { return }

                await MainActor.run {
                    guard !Task.isCancelled else { return }
                    if let playerItem = playerItem {
                        self.playbackController.load(
                            item: playerItem,
                            duration: totalDur,
                            targetFPS: Double(targetFPS),
                            seekToTime: savedPlayhead,
                            visualHoldImage: holdCGImage,
                            resumePlaying: wasPlaying
                        )
                    } else {
                        self.playbackController.clear()
                    }
                    self.playerVC.updateTimeDisplay()
                }
            } catch {
                if !Task.isCancelled {
                    DebugLogger.shared.log("ERRORE nella ricomposizione AVFoundation: \(error)", level: .error)
                    await MainActor.run {
                        self.playbackController.clear()
                    }
                }
            }
        }
    }

    // MARK: - Project Manager & History Engine Integration
    private func setupInitialProject() {
        if let doc = initialDocument {
            restoreProjectFromSnapshot(doc)
            DebugLogger.shared.log("Progetto '\(doc.name)' caricato da database SQLite locale.", level: .info)
        } else {
            let existing = ProjectDatabase.shared.getAllProjects()
            if let first = existing.first, let doc = ProjectDatabase.shared.loadProjectDocument(id: first.id) {
                restoreProjectFromSnapshot(doc)
                DebugLogger.shared.log("Progetto '\(doc.name)' caricato da database SQLite locale.", level: .info)
            } else {
                ProjectDatabase.shared.saveProjectImmediately(project: EditorProject.shared, mediaItems: mediaPoolVC.mediaItems)
            }
        }
        HistoryManager.shared.reset(withInitialTitle: "Progetto Aperto", project: EditorProject.shared, mediaItems: mediaPoolVC.mediaItems)
        updateHistoryNavButtons()

        let initialBackupDoc = ProjectDocumentData(project: EditorProject.shared, mediaItems: mediaPoolVC.mediaItems)
        ProjectBackupManager.shared.createBackupIfNeeded(document: initialBackupDoc, reason: "Apertura")
        ProjectBackupManager.shared.startPeriodicBackups { [weak self] in
            guard let self = self else { return nil }
            self.timelineModel.playheadSeconds = max(0.0, CMTimeGetSeconds(self.playbackController.accurateCurrentTime))
            return ProjectDocumentData(project: EditorProject.shared, mediaItems: self.mediaPoolVC.mediaItems)
        }
    }

    @objc private func onCopyDebugClicked() {
        DebugConsoleViewController.showWindow(relativeTo: view.window) { [weak self] in
            guard let self = self else { return "" }
            return DebugLogger.shared.buildDiagnosticReport(
                activeTimeline: self.timelineModel,
                playerStatus: self.playbackController.isPlaying ? "Playing" : "Paused @ \(self.playbackController.formattedCurrentTime) (fps=\(self.playbackController.fps))",
                mediaPoolCount: self.mediaPoolVC.mediaItems.count
            )
        }
    }

    @objc private func onKeyboardShortcutsClicked() {
        KeyboardShortcutsDialog.showModal(relativeTo: view.window)
    }

    @objc private func onOpenBackgroundJobsClicked() {
        BackgroundJobsPanel.shared.showPanel(relativeTo: view.window, force: true)
    }

    @objc private func onUtilityMenuClicked() {
        let items: [VisionMenuItem] = [
            .action(title: "Impostazioni Tastiera & Speed Editor...", icon: .keyboard) { [weak self] in
                self?.onKeyboardShortcutsClicked()
            },
            .action(title: "Log & Diagnostica...", icon: .fileCode2) { [weak self] in
                self?.onCopyDebugClicked()
            },
            .separator,
            .action(title: "Stato Cache Progetto...", icon: .database, iconColor: .systemCyan) { [weak self] in
                self?.onOpenCacheManagerClicked()
            },
            .action(title: "Coda Elaborazioni Background...", icon: .rocket, iconColor: .systemOrange) { [weak self] in
                self?.onOpenBackgroundJobsClicked()
            }
        ]
        VisionMenu(items: items).show(below: utilityMenuBtn, minWidth: 230)
    }

    @objc private func onOpenCacheManagerClicked() {
        let dlg = CacheManagerDialog(
            mediaItemsProvider: { [weak self] in self?.mediaPoolVC.mediaItems ?? [] },
            onRemoveProjectProxies: { [weak self] in
                guard let self = self else { return }
                var updated = self.mediaPoolVC.mediaItems
                for i in 0..<updated.count {
                    if let p = updated[i].proxyURL {
                        try? FileManager.default.removeItem(at: p)
                        updated[i].proxyURL = nil
                    }
                }
                self.mediaPoolVC.setMediaItems(updated)
                self.playerVC.updateProxyUI()
                ProjectDatabase.shared.saveProjectImmediately(project: EditorProject.shared, mediaItems: updated)
            },
            onAuditTimelineRequested: { [weak self] in
                self?.triggerAudioCacheAudit()
            }
        )
        dlg.showModal(relativeTo: view.window)
    }

    private func updateBackgroundJobsIndicator() {
        let busy = BackgroundJobsManager.shared.isBusy
        bgJobsIndicatorBtn.isHidden = !busy
        if busy {
            let pct = Int((BackgroundJobsManager.shared.overallActiveProgress * 100.0).rounded())
            bgJobsIndicatorBtn.title = "● Cache \(pct)%"
        }
    }

    private func triggerAudioCacheAudit(forceDuckerRecompute: Bool = false) {
        let tl = self.timelineModel
        BackgroundJobsManager.shared.auditTimelineAudioCache(
            for: tl,
            forceDuckerRecompute: forceDuckerRecompute
        ) { [weak self] in
            guard let self = self else { return }
            self.timelineVC.reloadTimelineUI()
            self.audioInspectorVC.refreshFromModel()
            self.rebuildComposition(preserveVisualSnapshot: true)
        }
    }

    @objc public func exportCurrentProjectArchive() {
        timelineModel.playheadSeconds = max(0.0, CMTimeGetSeconds(playbackController.accurateCurrentTime))
        let currentDoc = ProjectDocumentData(project: EditorProject.shared, mediaItems: mediaPoolVC.mediaItems)
        ProjectDatabase.shared.saveDocumentImmediately(currentDoc)
        ProjectTransferCoordinator.presentExportPanel(for: currentDoc, relativeTo: view.window)
    }

    @objc public func importProjectArchiveFromPanel() {
        ProjectTransferCoordinator.presentImportPanel(relativeTo: view.window) { [weak self] result in
            guard let self = self else { return }
            ProjectTransferCoordinator.presentPostImportDialog(
                for: result,
                relativeTo: self.view.window,
                openButtonTitle: "Apri Progetto",
                secondaryButtonTitle: "Salva nel Project Manager"
            ) { [weak self] doc in
                self?.switchToOpenedProject(doc, historyTitle: "Progetto Importato")
            }
        }
    }

    public func switchToOpenedProject(_ doc: ProjectDocumentData, historyTitle: String = "Progetto Aperto") {
        if doc.id != EditorProject.shared.projectId {
            timelineModel.playheadSeconds = max(0.0, CMTimeGetSeconds(playbackController.accurateCurrentTime))
            let prevDoc = ProjectDocumentData(project: EditorProject.shared, mediaItems: mediaPoolVC.mediaItems)
            ProjectDatabase.shared.saveDocumentImmediately(prevDoc)
            ProjectBackupManager.shared.createBackupIfNeeded(document: prevDoc, reason: "Cambio progetto")
        }
        restoreProjectFromSnapshot(doc)
        HistoryManager.shared.reset(withInitialTitle: historyTitle, project: EditorProject.shared, mediaItems: mediaPoolVC.mediaItems)
        updateHistoryNavButtons()
    }

    @objc public func openProjectManager() {
        timelineModel.playheadSeconds = max(0.0, CMTimeGetSeconds(playbackController.accurateCurrentTime))
        let currentDoc = ProjectDocumentData(project: EditorProject.shared, mediaItems: mediaPoolVC.mediaItems)
        ProjectDatabase.shared.saveDocumentImmediately(currentDoc)
        ProjectBackupManager.shared.createBackupIfNeeded(document: currentDoc, reason: "Checkpoint")
        if projectManagerWC == nil {
            projectManagerWC = ProjectManagerWindowController()
            projectManagerWC?.activeLiveDocumentProvider = { [weak self] in
                guard let self = self else { return nil }
                self.timelineModel.playheadSeconds = max(0.0, CMTimeGetSeconds(self.playbackController.accurateCurrentTime))
                return ProjectDocumentData(project: EditorProject.shared, mediaItems: self.mediaPoolVC.mediaItems)
            }
            projectManagerWC?.onOpenProject = { [weak self] doc in
                self?.switchToOpenedProject(doc, historyTitle: "Progetto Aperto")
            }
            projectManagerWC?.onCreateNewProject = { [weak self] name in
                self?.createNewProject(name: name)
            }
        }
        projectManagerWC?.showModal(relativeTo: view.window)
    }

    private func createNewProject(name: String) {
        let newProj = EditorProject()
        newProj.projectName = name
        let blankDoc = ProjectDocumentData(project: newProj, mediaItems: [])
        ProjectDatabase.shared.saveDocumentImmediately(blankDoc)
        switchToOpenedProject(blankDoc, historyTitle: "Nuovo Progetto")
        DebugLogger.shared.log("Nuovo progetto creato: '\(name)'.", level: .info)
    }

    @objc public func toggleHistoryPopover() {
        if historyPopover == nil {
            let popover = NSPopover()
            popover.behavior = .transient
            let hvc = HistoryPanelViewController()
            hvc.onRestoreSnapshot = { [weak self] snapshot in
                self?.restoreProjectFromSnapshot(snapshot)
            }
            hvc.onJumpToHistory = { [weak self] pastIndex in
                self?.performJumpToHistory(pastIndex: pastIndex)
            }
            hvc.onPerformUndo = { [weak self] in
                self?.performUndo()
            }
            hvc.onPerformRedo = { [weak self] in
                self?.performRedo()
            }
            popover.contentViewController = hvc
            self.historyPopover = popover
            self.historyVC = hvc
        }

        if historyPopover?.isShown == true {
            historyPopover?.close()
        } else {
            historyVC?.reloadHistoryUI()
            historyPopover?.show(relativeTo: historyBtn.bounds, of: historyBtn, preferredEdge: .maxY)
        }
    }

    @objc private func performUndoAction() {
        performUndo()
    }

    @objc private func performRedoAction() {
        performRedo()
    }

    public func performUndo() {
        if let snapshot = HistoryManager.shared.undo(currentProject: EditorProject.shared, currentMediaItems: mediaPoolVC.mediaItems) {
            restoreProjectFromSnapshot(snapshot, preservePerTimelinePlayheads: true)
            DebugLogger.shared.log("Undo eseguito: \(HistoryManager.shared.currentTitle)", level: .info)
        }
    }

    public func performRedo() {
        if let snapshot = HistoryManager.shared.redo(currentProject: EditorProject.shared, currentMediaItems: mediaPoolVC.mediaItems) {
            restoreProjectFromSnapshot(snapshot, preservePerTimelinePlayheads: true)
            DebugLogger.shared.log("Redo eseguito: \(HistoryManager.shared.currentTitle)", level: .info)
        }
    }

    public func performJumpToHistory(pastIndex: Int) {
        if let snapshot = HistoryManager.shared.jumpTo(pastIndex: pastIndex, currentProject: EditorProject.shared, currentMediaItems: mediaPoolVC.mediaItems) {
            restoreProjectFromSnapshot(snapshot, preservePerTimelinePlayheads: true)
            DebugLogger.shared.log("Cronologia ripristinata a: \(HistoryManager.shared.currentTitle)", level: .info)
        }
    }

    public func restoreProjectFromSnapshot(_ snapshot: ProjectDocumentData, preservePerTimelinePlayheads: Bool = false) {
        self.savedTimelineBeforeCompare = nil
        if preservePerTimelinePlayheads && !self.timelineModel.isTemporaryCompare {
            self.timelineModel.playheadSeconds = max(0.0, CMTimeGetSeconds(playbackController.accurateCurrentTime))
        }
        // L'altezza visiva delle tracce e la posizione della testina per timeline/selezione restano proprietà per-timeline durante Undo/Redo
        let preservedTrackHeights: [UUID: (video: [Int: Double], audio: [Int: Double])] = Dictionary(
            uniqueKeysWithValues: EditorProject.shared.timelines.map {
                ($0.id, ($0.videoTrackHeights, $0.audioTrackHeights))
            }
        )
        let preservedPlayheads: [UUID: Double] = preservePerTimelinePlayheads
            ? Dictionary(uniqueKeysWithValues: EditorProject.shared.timelines.map { ($0.id, $0.playheadSeconds) })
            : [:]
        let preservedGhostGaps: [UUID: Bool] = preservePerTimelinePlayheads
            ? Dictionary(uniqueKeysWithValues: EditorProject.shared.timelines.map { ($0.id, $0.isEmptyGapsHighlighted) })
            : [:]
        let restoredMedia = snapshot.mediaItems.map { $0.toMediaItem() }
        let backfilledCount: Int = zip(snapshot.mediaItems, restoredMedia).reduce(0) { count, pair in
            let wasMissingMeta = (pair.0.fileSizeBytes == nil || (pair.0.originalFileName?.isEmpty ?? true))
            let hasNowMeta = (pair.1.fileSizeBytes != nil && !pair.1.originalFileName.isEmpty)
            return count + ((wasMissingMeta && hasNowMeta) ? 1 : 0)
        }
        EditorProject.shared.reset(with: snapshot, restoredMedia: restoredMedia)
        for timeline in EditorProject.shared.timelines {
            if let heights = preservedTrackHeights[timeline.id] {
                timeline.videoTrackHeights = heights.video
                timeline.audioTrackHeights = heights.audio
            }
            if let ph = preservedPlayheads[timeline.id] {
                timeline.playheadSeconds = max(0.0, ph)
            }
            if let gh = preservedGhostGaps[timeline.id] {
                timeline.isEmptyGapsHighlighted = gh
            }
        }
        LUTEngine.shared.applySavedProjectState(enabled: snapshot.lutEnabled, presetRaw: snapshot.lutPreset, customPath: snapshot.lutCustomPath)
        mediaPoolVC.setMediaItems(restoredMedia)
        self.timelineModel = EditorProject.shared.activeTimeline
        let savedPlayhead = CMTime(seconds: max(0.0, self.timelineModel.playheadSeconds), preferredTimescale: 600)
        self.playbackController.setPlayheadForPendingReload(savedPlayhead)
        self.timelineVC.switchModel(self.timelineModel)
        self.audioInspectorVC.timelineModel = self.timelineModel
        self.mediaPoolVC.timelineModel = self.timelineModel
        self.mediaPoolVC.updateTimelinePopUp()
        self.mediaPoolVC.updateFolderPopUp()
        self.mediaPoolVC.refreshTimelineGrid()
        if self.isBottomTimelineGridVisible {
            self.refreshDualBottomGrid()
        }
        self.syncHybridViewerAndInspector(for: self.timelineModel)
        self.playerVC.updateProxyUI()
        self.updateActiveTimelinePill()
        self.rebuildComposition(preserveVisualSnapshot: false, explicitSeekTime: savedPlayhead)
        self.timelineVC.centerViewportOnPlayheadIfOutsideVisibleArea()
        self.triggerAudioCacheAudit()
        self.view.window?.title = "Vision — \(EditorProject.shared.projectName)"
        updateHistoryNavButtons()
        if !preservePerTimelinePlayheads && backfilledCount > 0 {
            ProjectDatabase.shared.saveProjectImmediately(project: EditorProject.shared, mediaItems: mediaPoolVC.mediaItems)
            DebugLogger.shared.log("Aggiornati metadati file (nome + byte esatti) per \(backfilledCount) clip del progetto per ricollegamenti futuri.", level: .info)
        } else {
            ProjectDatabase.shared.scheduleRealtimeAutosave(project: EditorProject.shared, mediaItems: mediaPoolVC.mediaItems)
        }
    }

    private func updateHistoryNavButtons() {
        navUndoBtn.isEnabled = HistoryManager.shared.canUndo
        navRedoBtn.isEnabled = HistoryManager.shared.canRedo
        let count = HistoryManager.shared.pastEntries.count
        historyBtn.toolTip = "Cronologia Azioni (\(count)) (⌘Y)"
    }
}
