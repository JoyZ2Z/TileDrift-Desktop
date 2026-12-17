#Requires AutoHotkey v2.0
#NoTrayIcon
; The included runtime's auto-execute section is skipped by ExitApp.
; Keep its hotkeys inactive while the test process is running.
Suspend true
OnError FailResizeTest
FailResizeTest(err, mode) {
    FileAppend(err.Message " at " err.File ":" err.Line " " err.Stack, "**")
    ExitApp 2
}
count := 0
AssertEdge(ok) {
    global count
    count++
    if !ok {
        FileAppend("FAIL " count, "*")
        ExitApp 1
    }
}
for i, expected in [4,3,5,1,0,2,7,6,8] {
    AssertEdge(ResizeSide(50+100*Mod(i-1,3),50+100*((i-1)//3),300,300)=expected)
    AssertEdge(ResolveEdge({side:expected}, false) = expected)
}
for ml in [0, -3120, 1920] {
    for pos in [[11,1553,true],[1567,3109,true],[600,2050,true],[11,3109,true],[-96,2960,false],[111,3150,false],[-2,3122,true]] {
        AssertEdge(ReadyForResize(pos[1]+ml,pos[2]+ml,ml,ml+3120) = pos[3])
    }
}
AssertEdge(!ResizeSide(-1,10,500,400))
AssertEdge(ColumnRequest(42, 2) = '{"type":"DragColumn","content":[42,2]}')
AssertEdge(ColumnRequest(42, 0) = '{"type":"DragColumn","content":[42,0]}')
for hit in [-1,0,1,2,6,7,8,9,18,19,20] {
    AssertEdge(!BorderSide(hit))
}
for i, point in [[1,150],[299,150],[150,1],[1,1],[299,1],[150,299],[1,299],[299,299]]
    AssertEdge(BorderSide(i+9) = ResizeSide(point[1],point[2],300,300) && BorderSide(i+9) = i)
; Pure in-memory callback replay. No hooks, actual input or cursor changes.
for anchor in [[-3120,-1080],[0,0],[3119,2079],[1553,600]] {
    m := GripMotion(anchor[1],anchor[2])
    GripMotion.active := m
    sample := Buffer(32,0)
    dx := 0, dy := 0
    for d in [[1,-1],[1,-1],[11,4],[60,-12],[-300,999],[0,-45],[227,-944]] {
        NumPut("int",m.x+d[1],"int",m.y+d[2],sample)
        AssertEdge(GripMouseEvent(0,0x200,sample.Ptr) = 1)
        dx += d[1], dy += d[2]
        AssertEdge(m.dx = dx && m.dy = dy && m.x = anchor[1] && m.y = anchor[2])
    }
    AssertEdge(ColumnFrame(m) = "[0,0,0]")
    NumPut("uint",1,sample,12)
    AssertEdge(GripMouseEvent(0,0x200,sample.Ptr) = 1 && !m.dx && !m.dy)
    m.stop()
    m.stop()
    AssertEdge(!GripMotion.active && m.done)
}
m := GripMotion(1553,600)
m.move(2072,599)
for phase in [0, 1, 2] {
    AssertEdge(ColumnFrame(m,phase) = "[" phase ",519,-1]")
}
; Check the native callback ABI with a private buffer only. Never register
; a hook with Windows or send input from this test.
cb := CallbackCreate(GripMouseEvent, "Fast", 3)
try {
    GripMotion.active := m
    sample := Buffer(32,0)
    NumPut("int",1555,"int",602,sample)
    Loop 64
        AssertEdge(DllCall(cb,"int",0,"uptr",0x200,"ptr",sample,"ptr") = 1)
    AssertEdge(ColumnFrame(m,1) = "[1,647,127]")
} finally {
    m.stop()
    CallbackFree(cb)
}
; Validate socket flags and failure teardown without opening a connection.
AssertEdge(DllCall("Ws2_32\WSAStartup","ushort",0x202,"ptr",Buffer(512,0)) = 0)
sock := DllCall("Ws2_32\socket","int",1,"int",1,"int",0,"ptr")
signal := false
try {
    signal := ColumnSignal(sock)
    AssertEdge(sock != -1 && signal)
    AssertEdge(!ColumnReply(sock,Buffer(128,0),signal))
} finally {
    DllCall("Ws2_32\closesocket","ptr",sock)
    if signal
        DllCall("Ws2_32\WSACloseEvent","ptr",signal.handle)
    DllCall("Ws2_32\WSACleanup")
}
desk := "0:0:15:2"
slot := {h:123, desk:desk, focus:0, owner:"123:456", at:A_TickCount-500, watch:{InProgress:true}}
AssertEdge(MinimizePair.pick("", slot,"123:456",true) = "skip")
AssertEdge(MinimizePair.pick(desk, 0,"",false) = "minimize")
AssertEdge(MinimizePair.pick(desk, slot,"123:456",true) = "restore")
AssertEdge(MinimizePair.pick(desk, slot,"123:456",false) = "minimize")
AssertEdge(MinimizePair.pick(desk, slot,"999:456",true) = "minimize")
AssertEdge(MinimizePair.pick(desk, slot,"",false) = "minimize")
slot.at := A_TickCount
AssertEdge(MinimizePair.pick(desk, slot,"123:456",false) = "skip")
AssertEdge(MinimizePair.pick(desk, slot,"123:456",true) = "restore")
; Returning after a different action never consumes the old minimize.
slot.at := A_TickCount - 3600000
slot.focus := 456
AssertEdge(MinimizePair.pick(desk, slot,slot.owner,true,456) = "restore")
AssertEdge(MinimizePair.pick(desk, slot,slot.owner,true,789) = "minimize")
for scope in ["1:0:15:2", "0:1:15:2", "0:0:16:2", "0:0:15:3"]
    AssertEdge(MinimizePair.pick(scope, slot,slot.owner,true,456) = "minimize")
slot.watch.InProgress := false
AssertEdge(MinimizePair.pick(desk, slot,slot.owner,true,456) = "minimize")
; The watch is non-blocking, text-free and stops on cancellation. No keys sent.
old := MinimizePair.arm(desk,123,slot.owner)
AssertEdge(old.watch.InProgress)
CancelPendingTap()
AssertEdge(!old.watch.InProgress && !MinimizePair.slot)
later := MinimizePair.arm(desk,456,"321:654")
MinimizePair.expired(old.watch)
MinimizePair.rememberFocus(old)
AssertEdge(MinimizePair.slot == later && later.watch.InProgress)
later.watch.Stop()
AssertEdge(MinimizePair.pick(desk,later,later.owner,true,987) = "minimize")
MinimizePair.clear()
AssertEdge(PadRequest("recent") = '{"type":"ToggleScratchpad","content":"Recent"}')
AssertEdge(PadRequest("add",123) = '{"type":"ToggleScratchpad","content":{"Add":123}}')
AssertEdge(PadRequest("remove",123) = '{"type":"ToggleScratchpad","content":{"Remove":123}}')
AssertEdge(PadRequest(123) = '{"type":"ToggleScratchpad","content":{"Pick":123}}')
AssertEdge(PadRequest("remove") = "" && PadRequest("unexpected") = "")
; A batched Win+A can already be complete when the down handler runs.
; Replay both edges without sending input or calling the desktop.
Loop 8 {
    AssertEdge(!LeftWinTap.start(false))
    AssertEdge(!LeftWinTap.guard && !LeftWinTap.finish())
}
AssertEdge(LeftWinTap.start(true))
AssertEdge(!LeftWinTap.start(false))
AssertEdge(!LeftWinTap.finish())
AssertEdge(LeftWinTap.start(true))
AssertEdge(LeftWinTap.finish())
; Exercise the tap guard without dispatching commands or sending desktop keys.
AssertEdge(!LeftWinTap.finish())
LeftWinTap.start(true)
AssertEdge(LeftWinTap.finish())
AssertEdge(!LeftWinTap.finish())
LeftWinTap.start(true)
LeftWinTap.cancel()
AssertEdge(!LeftWinTap.finish())
LeftWinTap.start(true)
Sleep 650
LeftWinTap.start(true)
AssertEdge(!LeftWinTap.finish())
LeftWinTap.start(true)
LeftWinTap.cancel()
LeftWinTap.start(true)
AssertEdge(!LeftWinTap.finish())
AssertEdge(!LeftWinTap.guard)
LeftWinTap.start(true)
LeftWinTap.start(true)
AssertEdge(LeftWinTap.finish())
AssertEdge(!LeftWinTap.finish())
; Keep the shell mask on the down path and only one natural release.
script := FileRead(A_ScriptDir "\..\runtime\AltResize.ahk")
down := InStr(script, "~*LWin::")
mask := InStr(script, 'SendEvent "{Blind}{vkE8}"')
AssertEdge(!InStr(script, "SendInput ") && !InStr(script, "#HotIf DesktopReady()"))
AssertEdge(InStr(script, '!+z::MinimizePair.press(true)'))
AssertEdge(InStr(script, '!z::MinimizePair.press(false)'))
AssertEdge(InStr(script, '{"type":"ToggleWorkspaceMinimize"}'))
up := InStr(script, "~*LWin Up::")
physicalGate := InStr(script, 'if !LeftWinTap.start(GetKeyState("LWin","P"))', true, down)
AssertEdge(down && down < physicalGate && physicalGate < mask && mask < up)
AssertEdge(!InStr(script, "{LWin up}"))
AssertEdge(!PadCycle.active())
AssertEdge(!PadCycle.finish())
AssertEdge(InStr(script, '$#SC029::PadChord("cycle", "SC029")'))
AssertEdge(InStr(script, 'cycled := PadCycle.finish()', true, up) > up)
AssertEdge(InStr(script, 'if alone && !cycled'))
AssertEdge(InStr(script, '~*RWin Up::PadCycle.finish()'))
AssertEdge(!InStr(script, 'PadChord("next"'))
Loop 12 {
    LeftWinTap.start(true)
    LeftWinTap.cancel()
    AssertEdge(!LeftWinTap.finish())
    LeftWinTap.start(true)
    AssertEdge(LeftWinTap.finish())
}
FileAppend("Passed " count " checks", "*")
ExitApp 0
#Include %A_ScriptDir%\..\runtime\AltResize.ahk
