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
AssertEdge(Managed(42,"[10,42,134]"))
AssertEdge(!Managed(42,"[10,421,134]"))
AssertEdge(!ResizeSide(-1,10,500,400))
AssertEdge(ColumnRequest(42, 2) = '{"type":"DragColumn","content":[42,2]}')
for phase in [0, 1, 2] {
    AssertEdge(ColumnFrame({x:1553,y:600}, 2072, 599, phase) = "[" phase ",519,-1]")
    AssertEdge(ColumnFrame({x:-200,y:10}, -201, 10, phase) = "[" phase ",-1,0]")
}
slot := {h:123, owner:"123:456",at:A_TickCount-500}
AssertEdge(MinimizePair.pick("", slot,"123:456",true) = "skip")
AssertEdge(MinimizePair.pick("0:0", 0,"",false) = "minimize")
AssertEdge(MinimizePair.pick("0:0", slot,"123:456",true) = "restore")
AssertEdge(MinimizePair.pick("0:0", slot,"123:456",false) = "minimize")
AssertEdge(MinimizePair.pick("0:0", slot,"999:456",true) = "minimize")
AssertEdge(MinimizePair.pick("0:0", slot,"",false) = "minimize")
slot.at := A_TickCount
AssertEdge(MinimizePair.pick("0:0", slot,"123:456",false) = "skip")
AssertEdge(MinimizePair.pick("0:0", slot,"123:456",true) = "restore")
; Exercise the tap guard without dispatching commands or sending desktop keys.
AssertEdge(!LeftWinTap.finish())
LeftWinTap.start()
AssertEdge(LeftWinTap.finish())
AssertEdge(!LeftWinTap.finish())
LeftWinTap.start()
LeftWinTap.cancel()
AssertEdge(!LeftWinTap.finish())
LeftWinTap.start()
Sleep 650
LeftWinTap.start()
AssertEdge(!LeftWinTap.finish())
LeftWinTap.start()
LeftWinTap.cancel()
LeftWinTap.start()
AssertEdge(!LeftWinTap.finish())
AssertEdge(!LeftWinTap.guard)
LeftWinTap.start()
LeftWinTap.start()
AssertEdge(LeftWinTap.finish())
AssertEdge(!LeftWinTap.finish())
; Keep the shell mask on the down path and only one natural release.
script := FileRead(A_ScriptDir "\..\runtime\AltResize.ahk")
down := InStr(script, "~*LWin::")
mask := InStr(script, 'Send "{Blind}{vkE8}"')
up := InStr(script, "~*LWin Up::")
AssertEdge(down && down < mask && mask < up)
AssertEdge(!InStr(script, "{LWin up}"))
AssertEdge(!PadCycle.active())
AssertEdge(!PadCycle.finish())
AssertEdge(InStr(script, '$#SC029::PadChord("cycle", "SC029")'))
AssertEdge(InStr(script, 'cycled := PadCycle.finish()', true, up) > up)
AssertEdge(InStr(script, 'if alone && !cycled'))
AssertEdge(InStr(script, '~*RWin Up::PadCycle.finish()'))
AssertEdge(!InStr(script, 'PadChord("next"'))
Loop 12 {
    LeftWinTap.start()
    LeftWinTap.cancel()
    AssertEdge(!LeftWinTap.finish())
    LeftWinTap.start()
    AssertEdge(LeftWinTap.finish())
}
FileAppend("Passed " count " checks", "*")
ExitApp 0
#Include %A_ScriptDir%\..\runtime\AltResize.ahk
