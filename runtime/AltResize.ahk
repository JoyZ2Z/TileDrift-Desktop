#Requires AutoHotkey v2.0
#SingleInstance Ignore
#NoTrayIcon
ListLines False
KeyHistory 0
CoordMode "Mouse", "Screen"
SetWinDelay -1
A_MenuMaskKey := "vkE8"
SetKeyDelay -1, -1

; Validate the owner once before enabling the static hotkeys. The launcher
; owns the script's lifetime. Also fail closed if its parent disappears.
if !DesktopReady()
    ExitApp
SetTimer CheckDesktopOwner, 5000

CheckDesktopOwner() {
    if !DesktopReady()
        ExitApp
}

; Restrict the binding to the daemon started from our own directory.
; A stale script cannot take shortcuts from another installation.
DesktopReady() {
    static owner := A_Args.Length && IsInteger(A_Args[1]) ? Integer(A_Args[1]) : 0
    static daemon := A_ScriptDir "\bin\komorebi.exe"
    ; Keep a synchronization handle to this instance. A recycled PID or a
    ; transient ProcessGetPath failure cannot change ownership mid-session.
    static process := 0
    if !process {
        try {
            id := owner ? ProcessExist(owner) : ProcessExist("komorebi.exe")
            if !id
                return false
            handle := DllCall("OpenProcess", "uint",0x100000, "int",0, "uint",id, "ptr")
            if !handle
                return false
            try {
                if ProcessGetPath(id) = daemon
                    process := handle
            } finally {
                if !process
                    DllCall("CloseHandle", "ptr",handle)
            }
        } catch {
            return false
        }
    }
    return process && DllCall("WaitForSingleObject", "ptr",process, "uint",0, "uint") = 0x102
}

; Windows WMSZ_* values, with the centre reserved for normal app input.
ResizeSide(x, y, w, h) {
    if x < 0 || y < 0 || x >= w || y >= h
        return 0
    return (3*x < w ? 1 : 3*x > 2*w ? 2 : 0)
         + (3*y < h ? 3 : 3*y > 2*h ? 6 : 0)
}

; Keep the original grip across activation. The manager uses the geometry
; after the focus pan, never the application's partially moved frame.
ReadyForResize(l, r, ml, mr) {
    return (l >= ml-2 && r <= mr+2) || r-l >= mr-ml
}

IsHeld(job) {
    return !job.motion.done && GetKeyState("LButton","P") && !GetKeyState("Escape","P")
        && WinActive(job.win) && !WinGetMinMax(job.win)
}

; Do not start a native drag against a stale screen rectangle while the
; newly activated column is still animating into view.
ResolveEdge(job, activating) {
    if !activating || !Mod(job.side,3)
        return job.side
    bounds := Buffer(16,0), info := Buffer(40,0)
    NumPut("uint",40,info)
    mon := DllCall("MonitorFromWindow","ptr",job.id,"uint",2,"ptr")
    if !mon || !DllCall("GetMonitorInfoW","ptr",mon,"ptr",info)
        return job.side
    ml := NumGet(info,4,"int"), mr := NumGet(info,12,"int")
    deadline := A_TickCount+240
    scroll := -1
    loop {
        if DllCall("dwmapi\DwmGetWindowAttribute","ptr",job.id,"uint",9,"ptr",bounds,"uint",16)
            return job.side
        l := NumGet(bounds,0,"int"), r := NumGet(bounds,8,"int")
        if ReadyForResize(l,r,ml,mr)
            return job.side
        if scroll = -1
            scroll := IsScrolling()
        if !scroll
            return job.side
        if A_TickCount > deadline || !IsHeld(job)
            return 0
        Sleep 8
    }
}

; Only a partly off-screen window being activated needs this extra query.
IsScrolling() {
    return DeskQuery("FocusedWorkspaceLayout") = "Scrolling"
}

; A failed query must be distinguishable from workspace index zero.
DeskQuery(field) {
    return DeskRequest('{"type":"Query","content":"' field '"}')
}

ColumnRequest(id, side) {
    return '{"type":"DragColumn","content":[' id ',' side ']}'
}

DeskConnect(timeout) {
    path := EnvGet("LOCALAPPDATA") "\komorebi\komorebi.sock"
    if StrPut(path, "UTF-8") > 108
        return -1
    static winsock := Buffer(512, 0)
    static ready := DllCall("Ws2_32\WSAStartup", "ushort", 0x202, "ptr", winsock) = 0
    if !ready
        return -1
    s := DllCall("Ws2_32\socket", "int",1, "int",1, "int",0, "ptr")
    if s = -1
        return -1
    connected := false
    try {
        addr := Buffer(110, 0)
        NumPut("ushort",1,addr)
        StrPut(path, addr.Ptr + 2, 108, "UTF-8")
        if DllCall("Ws2_32\connect", "ptr",s, "ptr",addr, "int",110)
            return -1
        for option in [0x1006, 0x1005] {
            if DllCall("Ws2_32\setsockopt", "ptr",s, "int",0xffff, "int",option, "int*",timeout, "int",4)
                return -1
        }
        connected := true
        return s
    } finally {
        if !connected
            DllCall("Ws2_32\closesocket", "ptr",s)
    }
}

DeskSend(s, request, data) {
    n := StrPut(request chr(10), data, "UTF-8") - 1
    return DllCall("Ws2_32\send", "ptr",s, "ptr",data, "int",n, "int",0, "int") = n
}

DeskRequest(request, drag := false, timeout := 45) {
    s := DeskConnect(drag ? 300 : timeout)
    if s = -1
        return ""
    signal := false
    try {
        data := Buffer(128, 0)
        if drag {
            signal := ColumnSignal(s)
            if !signal
                return false
        }
        if !DeskSend(s, request, data)
            return ""
        if drag {
            reply := ColumnReply(s, data, signal)
            if reply != 1
                return false
            FollowColumn(s, data, drag, signal)
            return true
        }
        DllCall("Ws2_32\shutdown","ptr",s,"int",1)
        count := DllCall("Ws2_32\recv", "ptr",s, "ptr",data, "int",127, "int",0, "int")
        return count>0 ? Trim(StrGet(data,count,"UTF-8"), " " chr(10) chr(13)) : ""
    } finally {
        DllCall("Ws2_32\closesocket","ptr",s)
        if signal
            DllCall("Ws2_32\WSACloseEvent", "ptr",signal.handle)
    }
}

; Trigger only on a real non-client grip. Client splitters and scroll bars
; may use identical cursors, so the cursor alone is never sufficient.
BorderSide(hit) {
    return (hit >= 10 && hit <= 17) ? hit-9 : 0
}

; A physical press owns the hook, never a socket request. Windows supplies
; proposed screen pixels. Each proposal starts at the same stationary point.
; No ClipCursor state to restore, no cursor warps, no device-unit multiplier.
class GripMotion {
    static active := false
    dx := 0
    dy := 0
    done := false
    handle := 0

    __New(x, y) {
        this.x := x
        this.y := y
    }

    move(x, y) {
        this.dx := Max(-131072, Min(131072, this.dx + x - this.x))
        this.dy := Max(-131072, Min(131072, this.dy + y - this.y))
    }

    static start() {
        static proc := CallbackCreate(GripMouseEvent, "Fast", 3)
        if GripMotion.active
            return false
        point := Buffer(8)
        if !DllCall("GetPhysicalCursorPos", "ptr",point)
            return false
        m := GripMotion(NumGet(point,0,"int"), NumGet(point,4,"int"))
        m.handle := DllCall("SetWindowsHookExW", "int",14, "ptr",proc,
            "ptr",DllCall("GetModuleHandleW","ptr",0,"ptr"), "uint",0, "ptr")
        if !m.handle
            return false
        GripMotion.active := m
        return m
    }

    stop() {
        this.done := true
        if GripMotion.active == this
            GripMotion.active := false
        if this.handle {
            DllCall("UnhookWindowsHookEx", "ptr",this.handle)
            this.handle := 0
        }
    }
}

; Runs on the hotkey thread. Never query another process, send a frame or
; wait for input here. Pass button-up through even if Alt was released first.
GripMouseEvent(code, msg, data) {
    m := GripMotion.active
    if code = 0 && m && !m.done {
        if msg = 0x202 || msg = 0x201
            m.done := true
        else if msg = 0x200 {
            if !(NumGet(data,12,"uint") & 1)
                m.move(NumGet(data,0,"int"), NumGet(data,4,"int"))
            return 1
        }
    }
    return DllCall("CallNextHookEx","ptr",0,"int",code,"uptr",msg,"ptr",data,"ptr")
}

; WSAEventSelect also makes the socket nonblocking. Wake on FD_READ or
; FD_CLOSE rather than sleeping for a system timer tick on every frame.
ColumnSignal(s) {
    wait := Buffer(A_PtrSize)
    events := Buffer(44, 0)
    handle := DllCall("Ws2_32\WSACreateEvent","ptr")
    if !handle
        return false
    if DllCall("Ws2_32\WSAEventSelect", "ptr",s, "ptr",handle, "int",0x21) {
        DllCall("Ws2_32\WSACloseEvent", "ptr",handle)
        return false
    }
    NumPut("ptr",handle,wait)
    return {handle:handle, wait:wait, events:events}
}

; Keep the hook responsive while waiting for the manager. In particular
; never block the input thread in recv during a focus animation.
ColumnReply(s, data, signal) {
    start := A_TickCount
    loop {
        n := DllCall("Ws2_32\recv", "ptr",s, "ptr",data, "int",1, "int",0, "int")
        if n = 1
            return NumGet(data, 0, "uchar") - Ord("0")
        if n != -1 || DllCall("Ws2_32\WSAGetLastError") != 10035
            return 0
        left := 360 - ((A_TickCount-start) & 0xFFFFFFFF)
        if left <= 0
            return 0
        ready := DllCall("MsgWaitForMultipleObjectsEx", "uint",1, "ptr",signal.wait,
            "uint",left, "uint",0x40, "uint",4, "uint")
        if ready = 0 {
            if DllCall("Ws2_32\WSAEnumNetworkEvents","ptr",s,"ptr",signal.handle,"ptr",signal.events)
                return 0
        } else if ready = 1 {
            Sleep -1
        } else
            return 0
    }
}

ColumnFrame(motion, phase := 0) {
    return "[" phase "," motion.dx "," motion.dy "]"
}

; One frame in flight. Holding still needs only a two-second heartbeat.
FollowColumn(s, data, job, signal) {
    m := job.motion
    x := 0, y := 0, last := A_TickCount, retry := false
    loop {
        cancel := GetKeyState("Escape","P")
        done := m.done || cancel || !GetKeyState("LButton","P") || !WinActive(job.win)
        if done
            m.stop()
        if !done && !retry && m.dx = x && m.dy = y && A_TickCount-last < 2000 {
            Sleep 8
            continue
        }
        x := m.dx, y := m.dy
        frame := ColumnFrame(m, cancel ? 2 : done ? 1 : 0)
        if !DeskSend(s, frame, data) || done
            return
        last := A_TickCount
        reply := ColumnReply(s, data, signal)
        if reply != 1 && reply != 2
            return
        retry := reply = 2
        Sleep 8
    }
}

target := false
sizing := false
CanResize(border) {
    global target, sizing
    if sizing || LeftWinTap.guard
        return false
    if border && !InStr("|SizeWE|SizeNS|SizeNWSE|SizeNESW|Unknown|", "|" A_Cursor "|")
        return false
    target := false
    try {
        MouseGetPos &x, &y, &id
        if !id || !DesktopReady()
            return false
        win := "ahk_id " id
        if WinGetMinMax(win) != 0 || !(WinGetStyle(win) & 0x40000)
            return false
        if border {
            pos := ((y & 65535) << 16) | (x & 65535)
            hit := 0
            if !DllCall("SendMessageTimeoutW", "ptr",id, "uint",0x84, "uptr",0, "ptr",pos,
                "uint",0x23, "uint",12, "uptr*",&hit, "ptr")
                return false
            side := BorderSide(hit)
        } else {
            WinGetPos &l, &t, &w, &h, win
            side := ResizeSide(x-l, y-t, w, h)
        }
        if !side || DeskRequest(ColumnRequest(id, 0), false, 20) != "1"
            return false
        target := {id:id,win:win,side:side}
        return true
    }
    return false
}

#HotIf CanResize(true)
LButton::BeginResize(target)
#HotIf CanResize(false)
<!LButton::BeginResize(target)
#HotIf

BeginResize(job) {
    global sizing
    MinimizePair.clear()
    if !job || sizing || !GetKeyState("LButton","P")
        return
    sizing := job
    try {
        job.motion := GripMotion.start()
        if !job.motion
            return
        activating := !WinActive(job.win)
        if activating
            WinActivate job.win
        if !WinWaitActive(job.win,,0.15) || !IsHeld(job)
            return
        side := ResolveEdge(job, activating)
        if side && IsHeld(job)
            DeskRequest(ColumnRequest(job.id, side), job)
    } catch {
        ; Losing the target or the manager ends just this drag.
    } finally {
        if job.HasOwnProp("motion") && job.motion
            job.motion.stop()
        sizing := false
    }
}

#HotIf sizing
~*LButton Up:: {
    if GripMotion.active
        GripMotion.active.done := true
}
#HotIf

; A return slot belongs to one uninterrupted Alt+Z sequence. The watch
; accepts no text and ends on the first unrelated physical key.
class MinimizePair {
    static slot := 0
    static busy := false

    static clear() {
        old := this.slot
        this.slot := 0
        if old
            old.watch.Stop()
    }

    static arm(key, h, owner) {
        this.clear()
        watch := InputHook("V L0 I1")
        watch.KeyOpt("{All}", "E")
        watch.KeyOpt("{LAlt}{RAlt}{z}{vkE8}", "-E")
        watch.OnEnd := (ended) => MinimizePair.expired(ended)
        slot := {desk:key, h:h, owner:owner, at:A_TickCount, watch:watch, focus:0}
        this.slot := slot
        watch.Start()
        return slot
    }

    static expired(watch) {
        if this.slot && this.slot.watch == watch
            this.slot := 0
    }

    static rememberFocus(slot) {
        ; Sample the automatic hand-off only once. Ignore stale timers.
        if this.slot == slot && slot.watch.InProgress && DllCall("IsIconic","ptr",slot.h) {
            h := WinExist("A")
            if h != slot.h
                slot.focus := h
        }
    }

    static identity(h) {
        pid := 0
        tid := DllCall("GetWindowThreadProcessId","ptr",h,"uint*",&pid,"uint")
        return tid && pid ? pid ":" tid : ""
    }

    static pick(key, slot, owner, minimized, current := 0) {
        if key = ""
            return "skip"
        if !slot || !slot.watch.InProgress || key != slot.desk || owner = "" || owner != slot.owner
            return "minimize"
        if slot.focus && current && current != slot.focus
            return "minimize"
        if minimized
            return "restore"
        ; Never pass a second press on to the neighbour while Windows
        ; is still processing the first minimize.
        return ((A_TickCount-slot.at) & 0xffffffff) < 350 ? "skip" : "minimize"
    }

    static toggle() {
        current := WinExist("A")
        key := DeskQuery("MinimizeContext")
        if !RegExMatch(key, "^\d+:\d+:\d+:\d+$") || current != WinExist("A")
            return
        slot := this.slot
        op := this.pick(key, slot, slot ? this.identity(slot.h) : "",
            slot && DllCall("IsIconic","ptr",slot.h), current)
        if op = "skip"
            return
        this.clear()
        if op = "restore" {
            h := slot.h
            cloaked := 0
            if DllCall("dwmapi\DwmGetWindowAttribute","ptr",h,"uint",14,"uint*",&cloaked,"uint",4)
                return
            if cloaked {
                ; Only Komorebi may unpark a hidden Scratchpad member.
                PadDispatch(h)
            } else if DllCall("ShowWindowAsync","ptr",h,"int",9) {
                WinActivate "ahk_id " h
            }
            return
        }
        if !current || DllCall("IsIconic","ptr",current)
            return
        win := "ahk_id " current
        if WinGetClass(win) ~= "^(Progman|WorkerW|Shell_(Secondary)?TrayWnd|MultitaskingViewFrame|XamlExplorerHostIslandWindow)$"
            return
        owner := this.identity(current)
        if owner = "" || current != WinExist("A")
            return
        slot := this.arm(key, current, owner)
        if !DllCall("ShowWindowAsync","ptr",current,"int",6) {
            this.clear()
            return
        }
        SetTimer () => MinimizePair.rememberFocus(slot), -180
    }

    static press(batch) {
        if this.busy
            return
        this.busy := true
        try {
            if batch {
                this.clear()
                DeskNotify('{"type":"ToggleWorkspaceMinimize"}')
            } else {
                this.toggle()
            }
        } catch {
            this.clear()
        } finally {
            KeyWait "z"
            this.busy := false
        }
    }
}

$!z::MinimizePair.press(false)
$!+z::MinimizePair.press(true)
#HotIf MinimizePair.slot
~z::MinimizePair.clear()
#HotIf

; Keep both physical Win events intact. Mask Start on key-down so the shell
; never needs a second, synthetic Win release. L0 collects no text.
class LeftWinTap {
    static guard := 0
    static start(physical) {
        ; A program can send Win+A as one batch. The A may already be up
        ; before the watch starts. Only arm and mask a physical Left Win.
        if !physical {
            this.cancel()
            return false
        }
        if this.guard
            return true
        watch := InputHook("V L0 I1 T0.55")
        watch.KeyOpt("{All}", "E")
        watch.KeyOpt("{LWin}{vkE8}", "-E")
        this.guard := watch
        watch.Start()
        return true
    }
    static cancel() {
        ; Keep the cancelled press latched until key-up. Key repeat after
        ; a mouse click or Win+1 must not arm a second tap.
        if this.guard
            this.guard.Stop()
    }
    static finish() {
        watch := this.guard
        this.guard := 0
        if !watch
            return false
        alone := watch.InProgress
        watch.Stop()
        return alone
    }
}

; Native hotkey matching must not wait for a script predicate, a process
; lookup or IPC. SendEvent leaves the keyboard hook installed throughout.
~*LWin:: {
    Critical
    if !LeftWinTap.start(GetKeyState("LWin","P"))
        return
    SendEvent "{Blind}{vkE8}"
    MinimizePair.clear()
    if GetKeyState("Alt","P") || GetKeyState("Control","P") || GetKeyState("Shift","P") || GetKeyState("RWin","P")
        LeftWinTap.cancel()
}
~*LWin Up:: {
    Critical
    cycled := PadCycle.finish()
    alone := LeftWinTap.finish()
    Critical "Off"
    if alone && !cycled
        PadDispatch("recent")
}
~*RWin Up::PadCycle.finish()

CancelPendingTap() {
    LeftWinTap.cancel()
    MinimizePair.clear()
}

#HotIf LeftWinTap.guard || MinimizePair.slot
~*LButton::CancelPendingTap()
~*RButton::CancelPendingTap()
~*MButton::CancelPendingTap()
~*XButton1::CancelPendingTap()
~*XButton2::CancelPendingTap()
~*WheelUp::CancelPendingTap()
~*WheelDown::CancelPendingTap()
~*WheelLeft::CancelPendingTap()
~*WheelRight::CancelPendingTap()
#HotIf

DeskNotify(request) {
    s := DeskConnect(80)
    if s = -1
        return false
    try {
        return DeskSend(s, request, Buffer(128, 0))
    } finally {
        DllCall("Ws2_32\shutdown", "ptr",s, "int",1)
        DllCall("Ws2_32\closesocket", "ptr",s)
    }
}

PadRequest(action, h := 0) {
    if action = "recent"
        value := '"Recent"'
    else if action = "add" && h
        value := '{"Add":' h '}'
    else if action = "remove" && h
        value := '{"Remove":' h '}'
    else if IsInteger(action) && action > 0
        value := '{"Pick":' action '}'
    else
        return ""
    return '{"type":"ToggleScratchpad","content":' value '}'
}

PadDispatch(action) {
    h := (action = "add" || action = "remove") ? WinExist("A") : 0
    request := PadRequest(action, h)
    if request != "" && DesktopReady()
        DeskNotify(request)
}

; One connection per physical Win hold. All steps reach the manager in
; order. Closing it commits the selection even if this script exits.
class PadCycle {
    static socket := -1
    static active() => this.socket != -1
    static step() {
        if !this.active()
            this.socket := DeskConnect(45)
        if this.active() && !DeskSend(this.socket, '{"type":"ToggleScratchpad","content":"Cycle"}', Buffer(128,0))
            this.finish()
    }
    static finish() {
        if !this.active()
            return false
        s := this.socket
        this.socket := -1
        DllCall("Ws2_32\shutdown", "ptr",s, "int",1)
        DllCall("Ws2_32\closesocket", "ptr",s)
        return true
    }
}

; Consume the chord before dispatch so releasing Win cannot toggle it again.
; KeyWait rejects auto-repeat but allows repeated taps while holding Win.
PadChord(action, key) {
    Critical
    LeftWinTap.cancel()
    if action = "cycle" {
        PadCycle.step()
        if !GetKeyState("LWin","P") && !GetKeyState("RWin","P")
            PadCycle.finish()
    } else {
        PadCycle.finish()
        Critical "Off"
        PadDispatch(action)
    }
    Critical "Off"
    KeyWait key
}

$#SC029::PadChord("cycle", "SC029")
$#1::PadChord("add", "1")
$#2::PadChord("remove", "2")
