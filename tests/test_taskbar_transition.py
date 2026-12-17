"""Exercise actual Taskbar QML bindings with in-memory workspaces and native rows."""
import sys, os
from pathlib import Path
os.environ["QT_QPA_PLATFORM"]="offscreen"
from PyQt6.QtCore import QUrl
from PyQt6.QtGui import QGuiApplication
from PyQt6.QtQml import QQmlComponent, QQmlEngine
from PyQt6.QtTest import QTest
app=QGuiApplication([])
e=QQmlEngine()
source = Path(sys.argv[1]) if len(sys.argv)>1 else Path(__file__).resolve().parents[1]/"templates/yasb/widgets/Taskbar/Taskbar.qml"
s=source.read_text(encoding="utf8")
assert "FloatBadge" not in s and "floatingBadge" not in s
def part(a,b):
 i=s.index(a)
 return s[i:s.index(b,i)]
src='''pragma ComponentBehavior: Bound
import QtQuick
Item {
    id:taskbar
    property bool ready:false
    property bool vertical:false
    property string draggedKey:""
    property var order:[]
    property var settings:({grouping:false, titles:"never", iconSize:16, buttonPadding:5, sectionSpacing:5, spacing:4, animation:false,textColor:"white",selectedColor:"gray",buttonRadius:5})
    property bool motion:true
    property real shownExtent: extent
    property real paintWidth: shownExtent+(landing.width-shownExtent)*landing.mix
    property int countMotion:0
    QtObject {id:delegates; property int count:1
        function itemAt(i) {return {key:"window:3",relocate:(dx,reset)=>{ if(!reset)taskbar.countMotion++ }}}
    }
    property var state: [landing.tileEnd,landing.padStart,landing.entries.length]
    height:34
    function sample(f) {landing.phase=f}
    function prepare() {landing.prepare(1)}
    function many() { activeIds=[1,10,11,12,13,14]; targetIds=[3,7,8];nativeRows([1,10,11,12,13,14,90],1);presentButtons() }
    function reverse() {landing.reset()}
    function swap() {aperture.panning=false;targetIds=[4,3,7,8]}
    function abort() {trace=[];workspaceModel.desk=1;workspaceModel.desk=0}
    function back() {nativeRows([90,1],1);workspaceModel.desk=0}
    property bool wrongSide: {
        if (probe.count!==landing.entries.length) return true
        const edge=paintedSections.rules[0]
        for (let i=0;i<probe.count;i++) {
            const icon=probe.itemAt(i)
            if (icon && icon.modelData.floating && icon.opacity>0 && icon.x<edge) return true
        }
        return false
    }
    property var parkedTiles:[]
    property var owners:[]
    property var previewIds:landing.entries.map(i=>i.hwnd)
    function localFloats() {
        owners=[[91,0],[92,1],[93,-1],[99,-1]]
        nativeRows([1,90,91,92,93],1)
        allScreens.apps=[{id:"extra",windows:[91,92,93,94].map(h=>({hwnd:h,minimized:true,icon:"native"+h}))}]
        owners=owners.concat([[94,1]])
        presentButtons()
    }
    function transferRows(): string {
        const panel = {hwnd:31, title:"Taskmaster", process:"OneCommander.exe",
                       className:"HwndWrapper[OneCommander;;panel]", minimized:false}
        const main = Object.assign({},panel,{hwnd:99,title:"Downloads",className:"HwndWrapper[OneCommander;;main]"})
        const unrelated = Object.assign({},panel,{hwnd:33,process:"Other.exe"})
        raw = [{id:"files",windows:[panel,main]}, {id:"other",windows:[unrelated]}]
        allScreens.apps = [{id:"files",windows:[Object.assign({},panel,{hwnd:32,minimized:true})]}]
        return availableButtons.map(b => b.windows[0].hwnd).sort().join(",")
    }
    function loneTile(action) {
        workspaceModel.desk=1
        targetIds=action===1?[]:[3]
        parkedTiles=action===1?[[3,0]]:[]
        owners=[[3,1],[92,1]]
        nativeRows([3,92],3)
        if(action===1) raw=[{id:"a3",windows:[{hwnd:3,minimized:true,icon:"native3"}]},raw[1]]
        presentButtons()
    }
    function landFloats() { nativeRows([3,4,7,8,90,91,92,93],3); workspaceModel.desk=1;presentButtons() }
    property var raw:[]
    property var trace:[]
    property var activeIds:[1]
    property var targetIds: [3,4,7,8]
    property var floated: [7,8]
    function list(active, only) {
        return [0,1].map(index=>({
            index, active:active===index, windowOwners:taskbar.owners, minimizedTiles:index===1 ? parkedTiles : [], scratchpad:[{hwnd:99,source:"pad",hidden:true}],
            layout:"VerticalStack",tile:true,monocle:false,maximized:false,
            icons:(index===0?activeIds:targetIds).filter(h=>!only||!floated.includes(h))
            .map(h=>({hwnd:h,source:"icon"+h,floating:floated.includes(h)}))
        }))
    }
    function nativeRows(ids,focus) {
        raw=ids.map(h=>({id:"a"+h,windows:[{hwnd:h,active:h===focus,minimized:h>=90,icon:"native"+h}]}))
    }
    QtObject {id:workspaceModel; property int desk:0; property int monitorIndex:0;property bool connected:true;property bool paused:false;property var workspaces:taskbar.list(desk,false);property var viewportHwnds:[]}
    QtObject {id:aperture; property bool panning:true; property real width:78;property real originWidth:0}
    QtObject {id:apps;property var apps:taskbar.raw}
    QtObject {id:allScreens;property var apps:[]}
    QtObject {id:foreground;property var window:({hwnd:0})}
    Timer {id:windowUpdate;interval:180;onTriggered:taskbar.presentButtons()}
    '''+part("    readonly property var activeWorkspace:", "    readonly property color padColor:")+'''
    property var padKeys: []
    '''+part("    readonly property var tileOrder:", "    readonly property var buttonsByKey:")+'''
    '''+part('    onAvailableButtonsChanged:', '    onButtonsChanged:')+'''
    '''+part('    property var placement:', '    // The widget\'s own length')+'''
    '''+part('    function placeKeys(', '    function sync()')+'''
    // Use real destination delegates without fetching external icons.
    property color padColor:"cyan"
    '''+part('    component PadFrame:', '    Process { id: padAction')+'''
    '''+part('    // Passive destination strip.', '    // Two permanent separators.').replace('            model: landing.entries','            id:probe; model: landing.entries').replace('source: modelData.source','source: ""')+'''
    onButtonsChanged: {
        placeKeys(buttons.map(b=>b.key),renderedWorkspace!==presentedWorkspace)
        renderedWorkspace=presentedWorkspace
        const end=buttons.length-middleKeys.length-padKeys.length
        const ids=buttons.map(x=>x.windows[0].hwnd)
        trace=trace.concat([presentedWorkspace+"="+ids.slice(0,end).join(",")+"|"+ids.slice(end,end+middleKeys.length).join(",")+"|"+ids.slice(end+middleKeys.length).join(",")])
    }
    function init() {nativeRows([1,90],1);presentButtons();ready=true}
    function change(which) {
        trace=[]
        aperture.panning = which!==2
        if (which===3) targetIds=[3,4]
        if (which!==4) nativeRows([90,8,4,7,3],3)
        if (which===1) { workspaceModel.desk=1; nativeRows([90,7,3,8,4],7) }
        workspaceModel.desk=1

    }
    function late() {targetIds=[3,4,7,8];nativeRows([90,8,4,7,3],3)}
}'''
c=QQmlComponent(e)
c.setData(src.encode(),QUrl())
assert c.isReady(),c.errorString()
o=c.create()
result=o.transferRows()
assert result=="33,99",result
o.deleteLater()
print("Transfer panel excluded from both feeds, main and unrelated windows retained")
bad=[]
for i in range(5):
 o=c.create()
 assert o
 o.init(); QTest.qWait(12);o.change(i); QTest.qWait(28)
 if i in (3,4):o.late()
 QTest.qWait(235)
 log=o.property('trace').toVariant()
 print(i,log)
 committed=[r for r in log if r.startswith('0:1=')]
 if not committed or any(v!='0:1=3,4|7,8,90|99' for v in committed):bad.append(i)
 o.swap();QTest.qWait(20)
 assert o.property('trace').toVariant()[-1]=='0:1=4,3|7,8,90|99'
 assert o.property("countMotion")==1
 o.back();QTest.qWait(15)
 assert o.property('trace').toVariant()[-1]=='0:0=1|90|99'
 o.deleteLater();QTest.qWait(1)
assert not bad,bad
o=c.create()
o.init();QTest.qWait(10)
o.abort();QTest.qWait(20)
assert o.property("trace").toVariant()==[]
o.many()
for k in range(3):
 o.prepare()
 assert o.property("state").toVariant()==[1,4,5]
 for i in [*range(101),*range(99,-1,-1)]:
  o.sample(i/100)
  assert not o.property("wrongSide")
 o.reverse()
assert o.property("presentedWorkspace")=="0:0"
print("Transitions, float boundaries, tile swaps, rapid return and cancellation passed")

o=c.create()
o.init();o.localFloats();QTest.qWait(20)
assert o.property("trace").toVariant()[-1]=="0:0=1|90,91|99",o.property("trace").toVariant()
o.prepare()
assert o.property("previewIds").toVariant()==[3,4,7,8,90,92,94,99],o.property("previewIds").toVariant()
o.landFloats();QTest.qWait(230)
assert o.property("trace").toVariant()[-1]=="0:1=3,4|7,8,90,92,94|99",o.property("trace").toVariant()
o.back();QTest.qWait(230)
assert o.property("trace").toVariant()[-1]=="0:0=1|90,91|99",o.property("trace").toVariant()
print("Minimized float return, preview, deduplication and live indicator passed")

# Inactive preview, switched desk and return with a tile between two live siblings.
for slots, expected, preview in [
 ([[92,1]],"0:1=3,92,4|7,8,90,94|99",[3,92,4,7,8,90,94,99]),
 ([[92,0],[94,2]],"0:1=92,3,94,4|7,8,90|99",[92,3,94,4,7,8,90,99])]:
 o=c.create()
 o.init();o.setProperty("parkedTiles", slots);o.localFloats();QTest.qWait(15)
 o.prepare()
 assert o.property("previewIds").toVariant()==preview,o.property("previewIds").toVariant()
 assert o.property("state").toVariant()[0]==2+len(slots)
 o.landFloats();QTest.qWait(220)
 assert o.property("trace").toVariant()[-1]==expected,o.property("trace").toVariant()
 o.back();QTest.qWait(210)
 assert o.property("trace").toVariant()[-1]=="0:0=1|90,91|99"
 o.deleteLater()
print("Minimized tiles retain slots in preview, commit and return")

o=c.create()
o.init()
for action in [0,1,2,1,2]:
 o.loneTile(action); QTest.qWait(25)
 assert o.property("trace").toVariant()[-1]=="0:1=3|92|99",o.property("trace").toVariant()
print("Last tile minimize and repeated restore stay in their section")
