#Requires AutoHotkey v2.0
#SingleInstance Ignore
#NoTrayIcon
ListLines False
KeyHistory 0
CoordMode "Mouse", "Screen"
SetWinDelay -1
A_MenuMaskKey := "vkE8"

; Restrict the binding to the daemon started from our own directory.
; A stale script cannot take shortcuts from another installation.
DesktopReady() {
    static owner := A_Args.Length && IsInteger(A_Args[1]) ? Integer(A_Args[1]) : 0
    static daemon := A_ScriptDir "\bin\komorebi.exe"
    try {
        id := owner ? ProcessExist(owner) : ProcessExist("komorebi.exe")
        return id && ProcessGetPath(id) = daemon
    }
    return false
}

; Windows WMSZ_* values, with the centre reserved for normal app input.
ResizeSide(x, y, w, h) {
    if x < 0 || y < 0 || x >= w || y >= h
        return 0
    return (3*x < w ? 1 : 3*x > 2*w ? 2 : 0)
         + (3*y < h ? 3 : 3*y > 2*h ? 6 : 0)
}

Managed(id, list) {
    return id && RegExMatch(list, "(?:\[|,)\s*" id "\s*(?:,|\])")
}

; Keep the original grip. Only the manager knows which column or strip
; boundary is reached. Here we only wait for a focus pan to finish.
ReadyForResize(l, r, ml, mr) {
    return (l >= ml-2 && r <= mr+2) || r-l >= mr-ml
}

IsHeld(job) {
    return GetKeyState("LButton","P") && !GetKeyState("Escape","P")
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

DeskRequest(request, drag := false) {
    s := DeskConnect(drag ? 300 : 45)
    if s = -1
        return ""
    try {
        data := Buffer(128, 0)
        if !DeskSend(s, request, data)
            return ""
        if drag {
            reply := ColumnReply(s, data)
            if reply != 1
                return false
            ; Never switch to native sizing halfway through a failed stream.
            FollowColumn(s, data, drag)
            return true
        }
        DllCall("Ws2_32\shutdown","ptr",s,"int",1)
        count := DllCall("Ws2_32\recv", "ptr",s, "ptr",data, "int",127, "int",0, "int")
        return count>0 ? Trim(StrGet(data,count,"UTF-8"), " " chr(10) chr(13)) : ""
    } finally {
        DllCall("Ws2_32\closesocket","ptr",s)
    }
}

ColumnReply(s, data) {
    if DllCall("Ws2_32\recv", "ptr",s, "ptr",data, "int",1, "int",0, "int") != 1
        return 0
    return NumGet(data, 0, "uchar") - Ord("0")
}

ColumnFrame(job, x, y, phase := 0) {
    return "[" phase "," (x-job.x) "," (y-job.y) "]"
}

; The manager acknowledges each frame before we sample again. A busy app
; cannot queue a trail of stale mouse positions. No timer runs while idle.
FollowColumn(s, data, job) {
    global sizing
    x := job.x, y := job.y, last := A_TickCount, retry := false
    loop {
        cancel := GetKeyState("Escape","P")
        done := cancel || !sizing || !GetKeyState("LButton","P") || !WinActive(job.win)
        if job.HasOwnProp("released") {
            mx := job.released.x, my := job.released.y
        } else {
            MouseGetPos &mx, &my
        }
        if !done && !retry && mx = x && my = y && A_TickCount-last < 2000 {
            Sleep 8
            continue
        }
        x := mx, y := my
        frame := ColumnFrame(job, x, y, cancel ? 2 : done ? 1 : 0)
        n := StrPut(frame chr(10), data, "UTF-8") - 1
        if DllCall("Ws2_32\send", "ptr",s, "ptr",data, "int",n, "int",0, "int") != n || done
            return
        last := A_TickCount
        reply := ColumnReply(s, data)
        if reply != 1 && reply != 2
            return
        retry := reply = 2
        Sleep 8
    }
}

target := false
sizing := false
CanResize() {
    global target
    target := false
    try {
        MouseGetPos &x, &y, &id
        if !id || !DesktopReady()
            return false
        win := "ahk_id " id
        if WinGetMinMax(win) != 0 || !(WinGetStyle(win) & 0x40000)
            return false
        WinGetPos &l, &t, &w, &h, win
        side := ResizeSide(x-l, y-t, w, h)
        if !side || !Managed(id, FileRead(EnvGet("LOCALAPPDATA") "\komorebi\komorebi.hwnd.json"))
            return false
        target := {id:id,win:win, side:side, x:x, y:y, pos:((y & 65535)<<16) | (x & 65535)}
        return true
    }
    return false
}

#HotIf CanResize()
<!LButton:: {
    global target, sizing
    job := target
    target := false
    if !job
        return
    try {
        activating := !WinActive(job.win)
        if activating
            WinActivate job.win
        if !WinWaitActive(job.win,,0.15) || !GetKeyState("LButton", "P") || WinGetMinMax(job.win)
            return
        side := ResolveEdge(job, activating)
        if !side || !IsHeld(job)
            return
        sizing := job
        ; Only a rejected column request may start a Windows sizing loop.
        ; After the manager accepts, it is the only writer through button-up.
        if Mod(side, 3) && DeskRequest(ColumnRequest(job.id, side), job) {
            sizing := false
            return
        }
        if !sizing || !IsHeld(job) {
            sizing := false
            return
        }
        edge := DeskRequest('{"type":"ResizeDragEdge","content":[' job.id ',' side ']}')
        if IsInteger(edge)
            side := Integer(edge)
        if !side || !IsHeld(job) {
            sizing := false
            return
        }
        PostMessage 0x112, 0xF000 | side, job.pos,, job.win
    } catch {
        sizing := false
    }
}

; Pass the physical release through even when Alt was released first.
#HotIf sizing
~*LButton Up:: {
    global sizing
    if IsObject(sizing) {
        MouseGetPos &x, &y
        sizing.released := {x:x, y:y}
    }
    sizing := false
}
#HotIf

; Only Alt+Z creates a return slot. Focus transfers during minimization
; do not replace it. Keep at most one live slot per monitor/workspace.
class MinimizePair {
    static slots := Map()
    static desk() {
        m := DeskQuery("FocusedMonitorIndex")
        w := DeskQuery("FocusedWorkspaceIndex")
        return IsInteger(m) && IsInteger(w) ? m ":" w : ""
    }
    static identity(h) {
        pid := 0
        tid := DllCall("GetWindowThreadProcessId","ptr",h,"uint*",&pid,"uint")
        return tid && pid ? pid ":" tid : ""
    }
    static pick(key, slot, owner, minimized) {
        if key = ""
            return "skip"
        if !slot || owner = "" || owner != slot.owner
            return "minimize"
        if minimized
            return "restore"
        ; A fast second press can arrive before SW_MINIMIZE is visible.
        return A_TickCount-slot.at < 250 ? "skip" : "minimize"
    }
    static toggle() {
        current := WinExist("A")
        key := this.desk()
        if key = ""
            return
        slot := this.slots.Get(key, 0)
        op := this.pick(key, slot, slot ? this.identity(slot.h) : "",
            slot && DllCall("IsIconic","ptr",slot.h))
        if op = "skip"
            return
        if op = "restore" {
            h := slot.h
            cloaked := 0
            if DllCall("dwmapi\DwmGetWindowAttribute","ptr",h,"uint",14,"uint*",&cloaked,"uint",4)
                return
            if cloaked {
                ; Only Komorebi may unpark a hidden Scratchpad member.
                PadDispatch(h)
            } else {
                ; SW_RESTORE preserves a previously maximized window.
                if !DllCall("ShowWindowAsync","ptr",h,"int",9)
                    return
                WinActivate "ahk_id " h
            }
            this.slots.Delete(key)
            return
        }
        if slot
            this.slots.Delete(key)
        if !current || current != WinExist("A") || DllCall("IsIconic","ptr",current)
            return
        win := "ahk_id " current
        if WinGetClass(win) ~= "^(Progman|WorkerW|Shell_(Secondary)?TrayWnd|MultitaskingViewFrame|XamlExplorerHostIslandWindow)$"
            return
        owner := this.identity(current)
        if owner != "" && current = WinExist("A") && DllCall("ShowWindowAsync","ptr",current,"int",6)
            this.slots[key] := {h:current, owner:owner, at:A_TickCount}
    }
}

#HotIf DesktopReady()
!z:: {
    try MinimizePair.toggle()
    KeyWait "z"
}
#HotIf

; Keep both physical Win events intact. Mask Start on key-down so the shell
; never needs a second, synthetic Win release. L0 collects no text.
class LeftWinTap {
    static guard := 0
    static start() {
        if this.guard
            return
        watch := InputHook("V L0 I1 T0.55")
        watch.KeyOpt("{All}", "E")
        watch.KeyOpt("{LWin}", "-E")
        this.guard := watch
        watch.Start()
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

#HotIf DesktopReady()
~*LWin:: {
    Critical
    Send "{Blind}{vkE8}"
    LeftWinTap.start()
    if GetKeyState("Alt","P") || GetKeyState("Control","P") || GetKeyState("Shift","P") || GetKeyState("RWin","P")
        LeftWinTap.cancel()
}
#HotIf LeftWinTap.guard || PadCycle.active()
~*LWin Up:: {
    Critical
    cycled := PadCycle.finish()
    alone := LeftWinTap.finish()
    Critical "Off"
    if alone && !cycled
        PadDispatch("recent")
}
#HotIf PadCycle.active()
~*RWin Up::PadCycle.finish()
#HotIf LeftWinTap.guard
~*LButton::LeftWinTap.cancel()
~*RButton::LeftWinTap.cancel()
~*MButton::LeftWinTap.cancel()
~*XButton1::LeftWinTap.cancel()
~*XButton2::LeftWinTap.cancel()
~*WheelUp::LeftWinTap.cancel()
~*WheelDown::LeftWinTap.cancel()
#HotIf

PadDispatch(action) {
    static cli := A_ScriptDir "\bin\komorebi-window-action.exe"
    if !DesktopReady() || !FileExist(cli)
        return
    if action = "add" || action = "remove" {
        h := WinExist("A")
        if !h
            return
        action .= " " Format("{:d}", h)
    }
    try Run('"' cli '" scratchpad ' action,, "Hide")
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

#HotIf DesktopReady()
$#SC029::PadChord("cycle", "SC029")
$#1::PadChord("add", "1")
$#2::PadChord("remove", "2")
#HotIf
