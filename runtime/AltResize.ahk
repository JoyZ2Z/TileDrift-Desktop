#Requires AutoHotkey v2.0
#SingleInstance Ignore
#NoTrayIcon
ListLines False
KeyHistory 0
CoordMode "Mouse", "Screen"
SetWinDelay -1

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

; Outer drags in Scrolling use the inside edge. A full-height column
; has no vertical split, so its corners also resize horizontally.
InsideEdge(side, l, r, ml, mr, fullHeight) {
    if !Mod(side,3) || l < ml-2 || r > mr+2 || r <= l
        return side
    nearLeft := l-ml <= 24
    nearRight := mr-r <= 24
    if (nearLeft = nearRight) || r-l >= mr-ml-32
        return side
    vertical := fullHeight ? 0 : side-Mod(side,3)
    return vertical + (nearRight ? 1 : 2)
}

IsHeld(job) {
    return GetKeyState("LButton","P") && !GetKeyState("Escape","P")
        && WinActive(job.win) && !WinGetMinMax(job.win)
}

; Do not start a native drag against a stale screen rectangle while the
; newly activated column is still animating into view.
ResolveEdge(job, activating) {
    if !Mod(job.side,3)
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
        if !activating || (l >= ml-2 && r <= mr+2) || r-l >= mr-ml
            break
        if scroll = -1
            scroll := IsScrolling()
        if !scroll
            return job.side
        if A_TickCount > deadline || !IsHeld(job)
            return 0
        Sleep 8
    }
    full := Abs(NumGet(bounds,4,"int")-NumGet(info,24,"int"))<=36
         && Abs(NumGet(bounds,12,"int")-NumGet(info,32,"int"))<=36
    side := InsideEdge(job.side,l,r,ml,mr,full)
    if side = job.side
        return side
    if scroll = -1
        scroll := IsScrolling()
    return scroll ? side : job.side
}

; Verify the live layout once, only on a flush horizontal edge.
IsScrolling() {
    path := EnvGet("LOCALAPPDATA") "\komorebi\komorebi.sock"
    if StrPut(path, "UTF-8") > 108
        return false
    static winsock := Buffer(512, 0)
    static ready := DllCall("Ws2_32\WSAStartup", "ushort", 0x202, "ptr", winsock) = 0
    if !ready
        return false
    s := DllCall("Ws2_32\socket", "int",1, "int",1, "int",0, "ptr")
    if s = -1
        return false
    try {
        addr := Buffer(110, 0)
        NumPut("ushort",1,addr)
        StrPut(path, addr.Ptr + 2, 108, "UTF-8")
        if DllCall("Ws2_32\connect", "ptr",s, "ptr",addr, "int",110)
            return false
        if DllCall("Ws2_32\setsockopt", "ptr",s, "int",0xffff, "int",0x1006, "int*",45, "int",4)
            return false
        q := '{"type":"Query","content":"FocusedWorkspaceLayout"}' . chr(10)
        data := Buffer(128, 0)
        n := StrPut(q, data, "UTF-8")-1
        if DllCall("Ws2_32\send", "ptr",s, "ptr",data, "int",n, "int",0, "int") != n
            return false
        DllCall("Ws2_32\shutdown","ptr",s,"int",1)
        count := DllCall("Ws2_32\recv", "ptr",s, "ptr",data, "int",127, "int",0, "int")
        return count>0 && Trim(StrGet(data,count,"UTF-8"), " " chr(10) chr(13)) = "Scrolling"
    } finally {
        DllCall("Ws2_32\closesocket","ptr",s)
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
        target := {id:id,win:win, side:side, pos:((y & 65535)<<16) | (x & 65535)}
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
        sizing := true
        PostMessage 0x112, 0xF000 | side, job.pos,, job.win
    } catch {
        sizing := false
    }
}

; Pass the physical release through even when Alt was released first.
#HotIf sizing
~*LButton Up:: {
    global sizing
    sizing := false
}
#HotIf

; Copilot on this keyboard sends LWin + LShift + F23.
; No ordinary keys are bound outside that chord. Release dispatches a tap
; only if the chord has not already consumed a command.
class PadKey {
    static down := false
    static used := false
    static held := Map()
    static begin() {
        if !this.down {
            this.down := true
            this.used := false
            this.held.Clear()
        }
    }
    static press(action) {
        if !this.down || this.held.Has(action)
            return false
        this.held[action] := true
        this.used := true
        return true
    }
    static release(action) {
        if this.held.Has(action)
            this.held.Delete(action)
    }
    static finish() {
        tap := this.down && !this.used
        this.down := false
        this.used := false
        this.held.Clear()
        return tap
    }
}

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
PadPress(action) {
    if PadKey.press(action)
        PadDispatch(action)
}
PadClear() {
    if !GetKeyState("F23","P")
        PadKey.finish()
}

#HotIf GetKeyState("LWin","P") && GetKeyState("LShift","P") && DesktopReady()
*F23:: {
    PadKey.begin()
    SetTimer PadClear, -8000
}
#HotIf PadKey.down
*F23 Up:: {
    SetTimer PadClear, 0
    if PadKey.finish()
        PadDispatch("recent")
}
#HotIf PadKey.down && GetKeyState("F23","P")
*SC00D::PadPress("add")
*SC00D Up::PadKey.release("add")
*SC00C::PadPress("remove")
*SC00C Up::PadKey.release("remove")
*Space::PadPress("all")
*Space Up::PadKey.release("all")
*Backspace::PadPress("next")
*Backspace Up::PadKey.release("next")
#HotIf
