#Requires AutoHotkey v2.0
#NoTrayIcon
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
    for ml in [0, -3120, 1920] {
        for pos in [[11,1553,2],[1567,3109,1],[600,2050,0],[11,3109,0],[-96,3109,0],[11,3150,0]] {
            l := pos[1]+ml, r := pos[2]+ml
            h := Mod(expected,3)
            AssertEdge(InsideEdge(expected,l,r,ml,ml+3120,true) = ((h && pos[3]) ? pos[3] : expected))
            AssertEdge(InsideEdge(expected,l,r,ml,ml+3120,false) = ((h && pos[3]) ? expected-h+pos[3] : expected))
        }
    }
}
AssertEdge(Managed(42,"[10,42,134]"))
AssertEdge(!Managed(42,"[10,421,134]"))
AssertEdge(!ResizeSide(-1,10,500,400))
Loop 200 {
    PadKey.begin()
    AssertEdge(PadKey.press("next"))
    AssertEdge(!PadKey.press("next"))
    PadKey.release("next")
    AssertEdge(PadKey.press("next"))
    AssertEdge(!PadKey.finish())
    PadKey.begin()
    AssertEdge(PadKey.finish())
}
FileAppend("Passed " count " checks, scrolling=" IsScrolling(), "*")
ExitApp 0
#Include %A_ScriptDir%\..\runtime\AltResize.ahk
