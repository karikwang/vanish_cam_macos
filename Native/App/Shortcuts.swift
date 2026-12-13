import AppKit
import Carbon.HIToolbox

// Register the two combinations only while the camera is running. Never observe system keystrokes.
final class Shortcuts {
    private var handler: EventHandlerRef?
    private var keys: [EventHotKeyRef] = []
    var action: ((UInt32) -> Void)?

    func enable() -> Bool {
        disable()
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard),eventKind: UInt32(kEventHotKeyPressed))
        let result = InstallEventHandler(GetApplicationEventTarget(), { _,event,context in
            guard let event, let context else { return OSStatus(eventNotHandledErr) }
            var key = EventHotKeyID()
            guard GetEventParameter(event,EventParamName(kEventParamDirectObject),EventParamType(typeEventHotKeyID),
                                    nil,MemoryLayout<EventHotKeyID>.size,nil,&key) == noErr,
                  key.signature == 0x56414E43 else { return OSStatus(eventNotHandledErr) }
            Unmanaged<Shortcuts>.fromOpaque(context).takeUnretainedValue().action?(key.id)
            return noErr
        },1,&spec,Unmanaged.passUnretained(self).toOpaque(),&handler)
        guard result == noErr else { return false }
        for (id,code) in [(1,kVK_ANSI_T),(2,kVK_ANSI_C)] {
            var ref: EventHotKeyRef?
            let key = EventHotKeyID(signature: 0x56414E43,id: UInt32(id))
            guard RegisterEventHotKey(UInt32(code),UInt32(cmdKey | shiftKey),key,GetApplicationEventTarget(),0,&ref) == noErr,
                  let ref else { disable(); return false }
            keys.append(ref)
        }
        return true
    }
    func disable() {
        keys.forEach { UnregisterEventHotKey($0) }
        keys.removeAll()
        if let handler { RemoveEventHandler(handler) }
        handler = nil
    }
    deinit { disable() }
}
