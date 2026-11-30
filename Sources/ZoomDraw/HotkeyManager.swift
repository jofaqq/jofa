import AppKit
import Carbon.HIToolbox

/// 使用 Carbon 注册全局快捷键（无需 Accessibility 权限），支持动态重新注册、临时暂停
final class HotkeyManager {
    private struct Registration {
        let id: UInt32
        let keyCode: UInt32
        let carbonMods: UInt32
        let flags: NSEvent.ModifierFlags
        var ref: EventHotKeyRef?
        let handler: () -> Void
    }

    private var registrations: [UInt32: Registration] = [:]
    private var nextID: UInt32 = 1
    private var handlerInstalled = false
    /// 被暂停（已向系统注销、等待恢复）的快捷键
    private var suspended = Set<UInt32>()
    /// 兜底：应用自己弹窗（模态）时也能收到按键
    private var localMonitor: Any?
    /// 每个快捷键上次触发的时间（防止兜底监听重复触发）
    private var lastFired: [UInt32: Date] = [:]

    private static let signature = OSType(0x5A4D4452 /* "ZMDR" */)

    /// 返回 id，用于 unregister
    @discardableResult
    func register(keyCode: UInt32, modifiers: NSEvent.ModifierFlags, handler: @escaping () -> Void) -> UInt32? {
        installHandlerIfNeeded()
        installLocalMonitorIfNeeded()

        let id = nextID
        let carbonMods = carbonModifiers(from: modifiers)
        guard let ref = systemRegister(id: id, keyCode: keyCode, carbonMods: carbonMods) else { return nil }
        registrations[id] = Registration(id: id, keyCode: keyCode, carbonMods: carbonMods,
                                         flags: modifiers, ref: ref, handler: handler)
        nextID += 1
        return id
    }

    func unregister(id: UInt32) {
        suspended.remove(id)
        guard let reg = registrations.removeValue(forKey: id), let ref = reg.ref else { return }
        UnregisterEventHotKey(ref)
    }

    // MARK: 临时暂停

    /// 暂停除 `keep` 以外的全部快捷键：向系统注销，让按键能送到本应用当前的窗口（例如剪贴板面板里的 ⌘1–9）
    func suspend(except keep: Set<UInt32>) {
        for (id, reg) in registrations where !keep.contains(id) {
            guard let ref = reg.ref else { continue }
            UnregisterEventHotKey(ref)
            registrations[id]?.ref = nil
            suspended.insert(id)
        }
    }

    /// 恢复被暂停的快捷键
    func resume() {
        for id in suspended {
            guard let reg = registrations[id], reg.ref == nil else { continue }
            registrations[id]?.ref = systemRegister(id: id, keyCode: reg.keyCode, carbonMods: reg.carbonMods)
        }
        suspended.removeAll()
    }

    // MARK: 内部

    /// 应用内的按键兜底。
    ///
    /// Carbon 的全局快捷键正常情况下会先把按键截走，应用根本看不到它；如果还能看到，
    /// 说明这一次全局快捷键没生效（典型情况：应用自己弹了模态框，事件只在本应用里流转），
    /// 这时直接按注册表处理，弹框期间截图、放大、画笔依旧可用。
    private func installLocalMonitorIfNeeded() {
        guard localMonitor == nil else { return }
        localMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self else { return event }
            let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
                .subtracting([.capsLock, .numericPad, .function, .help])
            for (id, reg) in self.registrations where reg.ref != nil {
                guard reg.keyCode == UInt32(event.keyCode) else { continue }
                guard reg.flags.intersection(.deviceIndependentFlagsMask)
                    .subtracting([.capsLock, .numericPad, .function, .help]) == flags else { continue }
                // 刚被全局快捷键处理过（少数系统版本会把事件也送到应用），别重复触发
                if Date().timeIntervalSince(self.lastFired[id] ?? .distantPast) < 0.35 { return nil }
                let handler = reg.handler
                DispatchQueue.main.async { handler() }
                return nil
            }
            return event
        }
    }

    private func systemRegister(id: UInt32, keyCode: UInt32, carbonMods: UInt32) -> EventHotKeyRef? {
        var hotkeyRef: EventHotKeyRef?
        let hkID = EventHotKeyID(signature: Self.signature, id: id)
        let status = RegisterEventHotKey(keyCode, carbonMods, hkID, GetApplicationEventTarget(), 0, &hotkeyRef)
        if status != noErr {
            NSLog("[ZoomDraw] RegisterEventHotKey failed: \(status)")
            return nil
        }
        return hotkeyRef
    }

    private func carbonModifiers(from flags: NSEvent.ModifierFlags) -> UInt32 {
        var m: UInt32 = 0
        if flags.contains(.command) { m |= UInt32(cmdKey) }
        if flags.contains(.option)  { m |= UInt32(optionKey) }
        if flags.contains(.control) { m |= UInt32(controlKey) }
        if flags.contains(.shift)   { m |= UInt32(shiftKey) }
        return m
    }

    private func installHandlerIfNeeded() {
        guard !handlerInstalled else { return }
        handlerInstalled = true

        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard),
                                 eventKind: UInt32(kEventHotKeyPressed))

        let selfPtr = Unmanaged.passUnretained(self).toOpaque()

        InstallEventHandler(GetApplicationEventTarget(), { (_, eventRef, userData) -> OSStatus in
            guard let userData = userData, let eventRef = eventRef else { return noErr }
            var hkID = EventHotKeyID()
            let err = GetEventParameter(eventRef,
                                        EventParamName(kEventParamDirectObject),
                                        EventParamType(typeEventHotKeyID),
                                        nil,
                                        MemoryLayout<EventHotKeyID>.size,
                                        nil,
                                        &hkID)
            if err == noErr {
                let mgr = Unmanaged<HotkeyManager>.fromOpaque(userData).takeUnretainedValue()
                if let reg = mgr.registrations[hkID.id], reg.ref != nil {
                    mgr.lastFired[hkID.id] = Date()
                    DispatchQueue.main.async { reg.handler() }
                }
            }
            return noErr
        }, 1, &spec, selfPtr, nil)
    }
}
