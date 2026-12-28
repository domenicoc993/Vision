import AppKit

/// Singola scorciatoia personalizzabile associata a un comando `VisionCommandAction`.
public struct KeyboardShortcutBinding: Codable, Hashable, Identifiable, Sendable {
    public let id: String
    public var action: VisionCommandAction
    public var section: String
    public var primaryKeyIds: [String]
    public var modifierRawValue: UInt
    public var isCustom: Bool
    public var customDescription: String?

    public var modifiers: NSEvent.ModifierFlags {
        get { NSEvent.ModifierFlags(rawValue: modifierRawValue).intersection([.command, .option, .control, .shift]) }
        set { modifierRawValue = newValue.intersection([.command, .option, .control, .shift]).rawValue }
    }

    public var description: String {
        customDescription ?? action.displayTitle
    }

    public var keysLabel: String {
        KeyboardShortcutManager.formatKeysLabel(keyIds: primaryKeyIds, modifiers: modifiers)
    }

    public init(
        id: String,
        action: VisionCommandAction,
        section: String? = nil,
        primaryKeyIds: [String],
        modifiers: NSEvent.ModifierFlags = [],
        isCustom: Bool = false,
        customDescription: String? = nil
    ) {
        self.id = id
        self.action = action
        self.section = section ?? action.defaultSectionTitle
        self.primaryKeyIds = primaryKeyIds
        self.modifierRawValue = modifiers.intersection([.command, .option, .control, .shift]).rawValue
        self.isCustom = isCustom
        self.customDescription = customDescription
    }

    public func matches(modifierFilter: KeyboardModifierFilter) -> Bool {
        guard !primaryKeyIds.isEmpty else { return modifierFilter == .all }
        switch modifierFilter {
        case .all:
            return true
        case .base:
            return modifiers.isEmpty
        case .command:
            return modifiers.contains(.command)
        case .option:
            return modifiers.contains(.option)
        case .control:
            return modifiers.contains(.control)
        case .shift:
            return modifiers.contains(.shift)
        }
    }

    public func matches(query: String) -> Bool {
        guard !query.isEmpty else { return true }
        return description.lowercased().contains(query)
            || keysLabel.lowercased().contains(query)
            || section.lowercased().contains(query)
    }
}

/// Gestore centralizzato e persistente delle scorciatoie da tastiera di Vision.
public final class KeyboardShortcutManager {
    public static let shared = KeyboardShortcutManager()
    public static let shortcutsChangedNotification = Notification.Name("KeyboardShortcutManager.shortcutsChanged")

    private static let defaultsKey = "com.vision.customKeyboardShortcuts.v1"

    public private(set) var bindings: [KeyboardShortcutBinding] = []

    private init() {
        loadFromDefaults()
    }

    public static let defaultBindings: [KeyboardShortcutBinding] = [
        // GENERALE
        KeyboardShortcutBinding(id: "def_save_project", action: .saveProject, section: "GENERALE", primaryKeyIds: ["key-s"], modifiers: [.command]),
        KeyboardShortcutBinding(id: "def_open_pm", action: .openProjectManager, section: "GENERALE", primaryKeyIds: ["key-o"], modifiers: [.command]),
        KeyboardShortcutBinding(id: "def_export_visionproj", action: .exportVisionProj, section: "GENERALE", primaryKeyIds: ["key-e"], modifiers: [.shift, .command]),
        KeyboardShortcutBinding(id: "def_export_video", action: .exportVideo, section: "GENERALE", primaryKeyIds: ["key-e"], modifiers: [.option, .command]),
        KeyboardShortcutBinding(id: "def_export_fcpxml", action: .exportFCPXML, section: "GENERALE", primaryKeyIds: ["key-e"], modifiers: [.command]),
        KeyboardShortcutBinding(id: "def_undo", action: .undo, section: "GENERALE", primaryKeyIds: ["key-z"], modifiers: [.command]),
        KeyboardShortcutBinding(id: "def_redo_shift_cmd_z", action: .redo, section: "GENERALE", primaryKeyIds: ["key-z"], modifiers: [.shift, .command]),
        KeyboardShortcutBinding(id: "def_redo_cmd_y", action: .redo, section: "GENERALE", primaryKeyIds: ["key-y"], modifiers: [.command]),
        KeyboardShortcutBinding(id: "def_fullscreen", action: .toggleFullScreen, section: "GENERALE", primaryKeyIds: ["key-f"], modifiers: [.command]),
        KeyboardShortcutBinding(id: "def_zoom_fit", action: .zoomFit, section: "GENERALE", primaryKeyIds: ["key-z"]),
        KeyboardShortcutBinding(id: "def_select_all", action: .selectAll, section: "GENERALE", primaryKeyIds: ["key-a"], modifiers: [.command]),
        KeyboardShortcutBinding(id: "def_cut", action: .cut, section: "GENERALE", primaryKeyIds: ["key-x"], modifiers: [.command]),
        KeyboardShortcutBinding(id: "def_copy", action: .copy, section: "GENERALE", primaryKeyIds: ["key-c"], modifiers: [.command]),
        KeyboardShortcutBinding(id: "def_paste", action: .paste, section: "GENERALE", primaryKeyIds: ["key-v"], modifiers: [.command]),
        KeyboardShortcutBinding(id: "def_toggle_inspector", action: .toggleInspector, section: "GENERALE", primaryKeyIds: ["key-i"], modifiers: [.command]),

        // RIPRODUZIONE
        KeyboardShortcutBinding(id: "def_play_pause", action: .playPause, section: "RIPRODUZIONE", primaryKeyIds: ["key-space"]),
        KeyboardShortcutBinding(id: "def_fast_play", action: .fastPlayback, section: "RIPRODUZIONE", primaryKeyIds: ["key-l"], modifiers: [.shift]),
        KeyboardShortcutBinding(id: "def_step_back", action: .stepBack, section: "RIPRODUZIONE", primaryKeyIds: ["key-arrow-left"]),
        KeyboardShortcutBinding(id: "def_step_fwd", action: .stepForward, section: "RIPRODUZIONE", primaryKeyIds: ["key-arrow-right"]),
        KeyboardShortcutBinding(id: "def_focal_prev", action: .stepFocalPrev, section: "RIPRODUZIONE", primaryKeyIds: ["key-arrow-up"]),
        KeyboardShortcutBinding(id: "def_focal_next", action: .stepFocalNext, section: "RIPRODUZIONE", primaryKeyIds: ["key-arrow-down"]),

        // MONTAGGIO & SELEZIONE (TIMELINE)
        KeyboardShortcutBinding(id: "def_selection_mode", action: .selectionMode, section: "MONTAGGIO & SELEZIONE (TIMELINE)", primaryKeyIds: ["key-a"]),
        KeyboardShortcutBinding(id: "def_ripple_mode", action: .rippleTrimMode, section: "MONTAGGIO & SELEZIONE (TIMELINE)", primaryKeyIds: ["key-t"]),
        KeyboardShortcutBinding(id: "def_trim_start", action: .trimStart, section: "MONTAGGIO & SELEZIONE (TIMELINE)", primaryKeyIds: ["key-q"]),
        KeyboardShortcutBinding(id: "def_trim_end", action: .trimEnd, section: "MONTAGGIO & SELEZIONE (TIMELINE)", primaryKeyIds: ["key-w"]),
        KeyboardShortcutBinding(id: "def_toggle_source_bounds", action: .toggleSourceBounds, section: "MONTAGGIO & SELEZIONE (TIMELINE)", primaryKeyIds: ["key-u"]),
        KeyboardShortcutBinding(id: "def_split_s", action: .splitClip, section: "MONTAGGIO & SELEZIONE (TIMELINE)", primaryKeyIds: ["key-s"]),
        KeyboardShortcutBinding(id: "def_split_b", action: .splitClip, section: "MONTAGGIO & SELEZIONE (TIMELINE)", primaryKeyIds: ["key-b"]),
        KeyboardShortcutBinding(id: "def_prio_1", action: .priority1, section: "MONTAGGIO & SELEZIONE (TIMELINE)", primaryKeyIds: ["key-1", "key-numpad-1"]),
        KeyboardShortcutBinding(id: "def_prio_2", action: .priority2, section: "MONTAGGIO & SELEZIONE (TIMELINE)", primaryKeyIds: ["key-2", "key-numpad-2"]),
        KeyboardShortcutBinding(id: "def_prio_3", action: .priority3, section: "MONTAGGIO & SELEZIONE (TIMELINE)", primaryKeyIds: ["key-3", "key-numpad-3"]),
        KeyboardShortcutBinding(id: "def_prio_4", action: .priority4, section: "MONTAGGIO & SELEZIONE (TIMELINE)", primaryKeyIds: ["key-4", "key-numpad-4"]),
        KeyboardShortcutBinding(id: "def_prio_0", action: .priorityClear, section: "MONTAGGIO & SELEZIONE (TIMELINE)", primaryKeyIds: ["key-0", "key-numpad-0"]),
        KeyboardShortcutBinding(id: "def_marker", action: .toggleMarker, section: "MONTAGGIO & SELEZIONE (TIMELINE)", primaryKeyIds: ["key-m"]),
        KeyboardShortcutBinding(id: "def_clear_markers", action: .clearMarkers, section: "MONTAGGIO & SELEZIONE (TIMELINE)", primaryKeyIds: ["key-m"], modifiers: [.option]),
        KeyboardShortcutBinding(id: "def_close_gaps", action: .closeGaps, section: "MONTAGGIO & SELEZIONE (TIMELINE)", primaryKeyIds: ["key-w"], modifiers: [.option, .command]),
        KeyboardShortcutBinding(id: "def_snap", action: .toggleSnap, section: "MONTAGGIO & SELEZIONE (TIMELINE)", primaryKeyIds: ["key-n"]),
        KeyboardShortcutBinding(id: "def_lock", action: .toggleLock, section: "MONTAGGIO & SELEZIONE (TIMELINE)", primaryKeyIds: ["key-l"]),
        KeyboardShortcutBinding(id: "def_toggle_clip_enabled", action: .toggleClipEnabled, section: "MONTAGGIO & SELEZIONE (TIMELINE)", primaryKeyIds: ["key-d"]),
        KeyboardShortcutBinding(id: "def_approve", action: .toggleApproveClip, section: "MONTAGGIO & SELEZIONE (TIMELINE)", primaryKeyIds: ["key-backslash"]),
        KeyboardShortcutBinding(id: "def_restore_discarded", action: .restoreDiscardedClip, section: "MONTAGGIO & SELEZIONE (TIMELINE)", primaryKeyIds: ["key-r"], modifiers: [.shift]),
        KeyboardShortcutBinding(id: "def_toggle_color_grade", action: .toggleColorGrade, section: "MONTAGGIO & SELEZIONE (TIMELINE)", primaryKeyIds: ["key-d"], modifiers: [.shift]),
        KeyboardShortcutBinding(id: "def_color_palette", action: .colorPalette, section: "MONTAGGIO & SELEZIONE (TIMELINE)", primaryKeyIds: ["key-c"]),
        KeyboardShortcutBinding(id: "def_link_cmd", action: .toggleLink, section: "MONTAGGIO & SELEZIONE (TIMELINE)", primaryKeyIds: ["key-l"], modifiers: [.command]),
        KeyboardShortcutBinding(id: "def_link_opt", action: .toggleLink, section: "MONTAGGIO & SELEZIONE (TIMELINE)", primaryKeyIds: ["key-l"], modifiers: [.option]),
        KeyboardShortcutBinding(id: "def_sel_playhead", action: .toggleSelectionFollowsPlayhead, section: "MONTAGGIO & SELEZIONE (TIMELINE)", primaryKeyIds: ["key-p"], modifiers: [.option]),
        KeyboardShortcutBinding(id: "def_move_up", action: .moveClipUp, section: "MONTAGGIO & SELEZIONE (TIMELINE)", primaryKeyIds: ["key-arrow-up"], modifiers: [.option]),
        KeyboardShortcutBinding(id: "def_move_down", action: .moveClipDown, section: "MONTAGGIO & SELEZIONE (TIMELINE)", primaryKeyIds: ["key-arrow-down"], modifiers: [.option]),
        KeyboardShortcutBinding(id: "def_delete", action: .deleteWithGap, section: "MONTAGGIO & SELEZIONE (TIMELINE)", primaryKeyIds: ["key-backspace", "key-forward-delete"]),
        KeyboardShortcutBinding(id: "def_delete_e", action: .rippleDelete, section: "MONTAGGIO & SELEZIONE (TIMELINE)", primaryKeyIds: ["key-e"]),

        // GABBIE RITMATE
        KeyboardShortcutBinding(id: "def_cage_lock", action: .toggleCageLock, section: "GABBIE RITMATE", primaryKeyIds: ["key-g"]),
        KeyboardShortcutBinding(id: "def_align_cages", action: .alignToCages, section: "GABBIE RITMATE", primaryKeyIds: ["key-g"], modifiers: [.option]),
        KeyboardShortcutBinding(id: "def_sel_prev_clip", action: .selectPrevClip, section: "GABBIE RITMATE", primaryKeyIds: ["key-arrow-left"], modifiers: [.shift]),
        KeyboardShortcutBinding(id: "def_sel_next_clip", action: .selectNextClip, section: "GABBIE RITMATE", primaryKeyIds: ["key-arrow-right"], modifiers: [.shift]),
        KeyboardShortcutBinding(id: "def_slowmo_r", action: .toggleSlowMotion, section: "GABBIE RITMATE", primaryKeyIds: ["key-r"]),
        KeyboardShortcutBinding(id: "def_slowmo_opt_s", action: .toggleSlowMotion, section: "GABBIE RITMATE", primaryKeyIds: ["key-s"], modifiers: [.option]),
        KeyboardShortcutBinding(id: "def_slowmo_span", action: .slowMoMultiCage, section: "GABBIE RITMATE", primaryKeyIds: ["key-r"], modifiers: [.command]),
        KeyboardShortcutBinding(id: "def_span_up", action: .spanUp, section: "GABBIE RITMATE", primaryKeyIds: ["key-plus", "key-numpad-plus"], modifiers: [.option]),
        KeyboardShortcutBinding(id: "def_span_down", action: .spanDown, section: "GABBIE RITMATE", primaryKeyIds: ["key-minus", "key-numpad-minus"], modifiers: [.option]),
        KeyboardShortcutBinding(id: "def_slip_left", action: .slipLeft, section: "GABBIE RITMATE", primaryKeyIds: ["key-arrow-left"], modifiers: [.option]),
        KeyboardShortcutBinding(id: "def_slip_right", action: .slipRight, section: "GABBIE RITMATE", primaryKeyIds: ["key-arrow-right"], modifiers: [.option]),
        KeyboardShortcutBinding(id: "def_swap_left", action: .swapLeft, section: "GABBIE RITMATE", primaryKeyIds: ["key-arrow-left"], modifiers: [.command]),
        KeyboardShortcutBinding(id: "def_swap_right", action: .swapRight, section: "GABBIE RITMATE", primaryKeyIds: ["key-arrow-right"], modifiers: [.command]),

        // COLORE & MEMORIE (Resolve Style: Opt+1..6 salva, Cmd+1..6 incolla)
        KeyboardShortcutBinding(id: "def_color_mem_save_1", action: .saveColorMemory1, section: "COLORE & MEMORIE", primaryKeyIds: ["key-1", "key-numpad-1"], modifiers: [.option]),
        KeyboardShortcutBinding(id: "def_color_mem_save_2", action: .saveColorMemory2, section: "COLORE & MEMORIE", primaryKeyIds: ["key-2", "key-numpad-2"], modifiers: [.option]),
        KeyboardShortcutBinding(id: "def_color_mem_save_3", action: .saveColorMemory3, section: "COLORE & MEMORIE", primaryKeyIds: ["key-3", "key-numpad-3"], modifiers: [.option]),
        KeyboardShortcutBinding(id: "def_color_mem_save_4", action: .saveColorMemory4, section: "COLORE & MEMORIE", primaryKeyIds: ["key-4", "key-numpad-4"], modifiers: [.option]),
        KeyboardShortcutBinding(id: "def_color_mem_save_5", action: .saveColorMemory5, section: "COLORE & MEMORIE", primaryKeyIds: ["key-5", "key-numpad-5"], modifiers: [.option]),
        KeyboardShortcutBinding(id: "def_color_mem_save_6", action: .saveColorMemory6, section: "COLORE & MEMORIE", primaryKeyIds: ["key-6", "key-numpad-6"], modifiers: [.option]),
        KeyboardShortcutBinding(id: "def_color_mem_apply_1", action: .applyColorMemory1, section: "COLORE & MEMORIE", primaryKeyIds: ["key-1", "key-numpad-1"], modifiers: [.command]),
        KeyboardShortcutBinding(id: "def_color_mem_apply_2", action: .applyColorMemory2, section: "COLORE & MEMORIE", primaryKeyIds: ["key-2", "key-numpad-2"], modifiers: [.command]),
        KeyboardShortcutBinding(id: "def_color_mem_apply_3", action: .applyColorMemory3, section: "COLORE & MEMORIE", primaryKeyIds: ["key-3", "key-numpad-3"], modifiers: [.command]),
        KeyboardShortcutBinding(id: "def_color_mem_apply_4", action: .applyColorMemory4, section: "COLORE & MEMORIE", primaryKeyIds: ["key-4", "key-numpad-4"], modifiers: [.command]),
        KeyboardShortcutBinding(id: "def_color_mem_apply_5", action: .applyColorMemory5, section: "COLORE & MEMORIE", primaryKeyIds: ["key-5", "key-numpad-5"], modifiers: [.command]),
        KeyboardShortcutBinding(id: "def_color_mem_apply_6", action: .applyColorMemory6, section: "COLORE & MEMORIE", primaryKeyIds: ["key-6", "key-numpad-6"], modifiers: [.command])
    ]

    private func loadFromDefaults() {
        if let data = UserDefaults.standard.data(forKey: Self.defaultsKey),
           let decoded = try? JSONDecoder().decode([KeyboardShortcutBinding].self, from: data),
           !decoded.isEmpty {
            var merged = decoded.map { b -> KeyboardShortcutBinding in
                var copy = b
                // Migrazione: Backspace/Canc di default ora eseguono sempre Delete con scarto (`deleteWithGap`), mentre E esegue Ripple Delete
                if copy.id == "def_delete" && !copy.isCustom && copy.action == .rippleDelete {
                    copy.action = .deleteWithGap
                }
                return copy
            }
            let existingIds = Set(merged.map(\.id))
            // Aggiunge eventuali nuovi comandi introdotti in aggiornamenti futuri se non già personalizzati o conflittuali
            for def in Self.defaultBindings where !existingIds.contains(def.id) {
                let conflicts = merged.contains { existing in
                    existing.modifiers == def.modifiers && !Set(existing.primaryKeyIds).isDisjoint(with: Set(def.primaryKeyIds))
                }
                if !conflicts {
                    merged.append(def)
                }
            }
            bindings = merged
        } else {
            bindings = Self.defaultBindings
        }
    }

    private func saveAndNotify() {
        if let data = try? JSONEncoder().encode(bindings) {
            UserDefaults.standard.set(data, forKey: Self.defaultsKey)
        }
        NotificationCenter.default.post(name: Self.shortcutsChangedNotification, object: nil)
    }

    public func matchingBinding(for event: NSEvent) -> KeyboardShortcutBinding? {
        let mods = event.modifierFlags.intersection([.command, .option, .control, .shift])
        guard let keyId = KeyboardShortcutCatalog.keyId(for: event) else { return nil }
        return bindings.first { binding in
            !binding.primaryKeyIds.isEmpty &&
            binding.modifiers == mods &&
            binding.primaryKeyIds.contains(keyId)
        }
    }

    public func setShortcut(keyIds: [String], modifiers: NSEvent.ModifierFlags, for bindingId: String) {
        let normMods = modifiers.intersection([.command, .option, .control, .shift])
        let targetSet = Set(keyIds)
        for i in bindings.indices where bindings[i].id != bindingId {
            if bindings[i].modifiers == normMods && !Set(bindings[i].primaryKeyIds).isDisjoint(with: targetSet) {
                bindings[i].primaryKeyIds.removeAll { targetSet.contains($0) }
            }
        }
        if let idx = bindings.firstIndex(where: { $0.id == bindingId }) {
            bindings[idx].primaryKeyIds = keyIds
            bindings[idx].modifiers = normMods
        }
        saveAndNotify()
    }

    @discardableResult
    public func addCustomShortcut(
        action: VisionCommandAction,
        keyIds: [String],
        modifiers: NSEvent.ModifierFlags
    ) -> KeyboardShortcutBinding {
        let normMods = modifiers.intersection([.command, .option, .control, .shift])
        let targetSet = Set(keyIds)
        for i in bindings.indices {
            if bindings[i].modifiers == normMods && !Set(bindings[i].primaryKeyIds).isDisjoint(with: targetSet) {
                bindings[i].primaryKeyIds.removeAll { targetSet.contains($0) }
            }
        }
        let binding = KeyboardShortcutBinding(
            id: "custom_\(UUID().uuidString)",
            action: action,
            section: action.defaultSectionTitle,
            primaryKeyIds: keyIds,
            modifiers: normMods,
            isCustom: true
        )
        bindings.append(binding)
        saveAndNotify()
        return binding
    }

    public func clearShortcut(bindingId: String) {
        if let idx = bindings.firstIndex(where: { $0.id == bindingId }) {
            if bindings[idx].isCustom {
                bindings.remove(at: idx)
            } else {
                bindings[idx].primaryKeyIds = []
                bindings[idx].modifiers = []
            }
            saveAndNotify()
        }
    }

    public func resetToDefaults() {
        bindings = Self.defaultBindings
        saveAndNotify()
    }

    public static func formatKeysLabel(keyIds: [String], modifiers: NSEvent.ModifierFlags) -> String {
        guard !keyIds.isEmpty else { return "Non assegnato" }
        var modParts: [String] = []
        if modifiers.contains(.control) { modParts.append("⌃") }
        if modifiers.contains(.option) { modParts.append("⌥") }
        if modifiers.contains(.shift) { modParts.append("⇧") }
        if modifiers.contains(.command) { modParts.append("⌘") }

        let keyDisplay = shortKeyDisplay(for: keyIds.first ?? "")
        if modParts.isEmpty {
            if keyIds.count > 1, keyIds.contains("key-backspace"), keyIds.contains("key-forward-delete") {
                return "⌫ / ⌦"
            }
            return keyDisplay
        }
        return (modParts + [keyDisplay]).joined(separator: " ")
    }

    private static func shortKeyDisplay(for keyId: String) -> String {
        switch keyId {
        case "key-space": return "Spazio"
        case "key-arrow-left": return "←"
        case "key-arrow-right": return "→"
        case "key-arrow-up": return "↑"
        case "key-arrow-down": return "↓"
        case "key-backspace": return "⌫"
        case "key-forward-delete": return "⌦"
        case "key-enter-main", "key-numpad-enter": return "↩"
        case "key-tab": return "Tab"
        case "key-esc": return "Esc"
        case "key-plus", "key-numpad-plus": return "+"
        case "key-minus", "key-numpad-minus": return "−"
        case "key-backslash": return "\\"
        case "key-comma": return ","
        case "key-period": return "."
        case "key-apostrophe": return "'"
        default:
            if keyId.hasPrefix("key-numpad-") {
                return "Num " + keyId.replacingOccurrences(of: "key-numpad-", with: "").uppercased()
            }
            if keyId.hasPrefix("key-") {
                return keyId.replacingOccurrences(of: "key-", with: "").uppercased()
            }
            return keyId.uppercased()
        }
    }
}
