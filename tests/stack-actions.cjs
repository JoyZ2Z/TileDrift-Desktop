// Run the real QML functions against in-memory window lists and a command double.
const fs = require("node:fs");
const assert = require("node:assert/strict");
const widget = name => fs.readFileSync(require("node:path").join(__dirname,
    "../templates/yasb/widgets", name, name + ".qml"), "utf8");
const stack = widget("KomoStack"), task = widget("Taskbar");
assert.doesNotMatch(task, /visible:\s*button\.floating\b/, "Workspace floats use a separate section without corner badges");
assert.ok(task.includes("button.padFocused ? 0.26 * button.padLevel : 0"));
const padLight=method(task,"padHighlight");
for (const focus of [9,5,0,8,9]) {
    assert.deepEqual([9,5].map(h=>padLight(h,false,focus)), [+(focus===9),+(focus===5)]);
    assert.equal(padLight(focus,true,focus),0);
}
assert.doesNotMatch(stack, /["']state["']|query\.run|minimize-covered/);
function method(source, name, deps = {}) {
    const i = source.indexOf("function " + name + "(");
    assert.ok(i >= 0);
    const end = source.indexOf("\n    }", i);
    return new Function(...Object.keys(deps), source.slice(i, end + 6) + "\nreturn " + name)(...Object.values(deps));
}
const invoked = [];
const context = { workspace: {focused:true, floatCount:1, tiledHwnd:12}, needsFocusCheck:true };
const workspaces = {connected:true, paused:false};
const refresh = method(stack,"refresh",{stack:context,workspaces,desktopAction:"helper",
    recoverFocus:{running:false,run(){invoked.push(this.command)}}});
for (let i=0; i<100; ++i) refresh();
context.workspace.floatCount = 0;
workspaces.paused = true;
refresh();
workspaces.paused = false;
refresh();
assert.deepEqual(invoked, [["helper","recover-focus","12"]]);
const group=method(task,"groupScratchpad"), layout=method(task,"sectionLayout");
const rows=[4,5,8,9,10].map(hwnd=>({key:hwnd,windows:[{hwnd}]}));
for (const hidden of [true,false]) {
    const {regular,pad}=group(rows,[{hwnd:9,hidden},{hwnd:5,hidden:!hidden}]);
    assert.deepEqual(regular.map(x=>x.key),[4,8,10]);
    assert.deepEqual(pad.map(x=>x.key),[9,5]);
}
const keys=[4,8,10,9,5], sizes=Object.fromEntries(keys.map(k=>[k,24]));
for(let mask=0; mask<32; mask++) {
    const ids=keys.filter((k,i)=> mask & (1<<i));
    const res=layout(ids,sizes,new Set([9,5]),new Set([10]),2,10);
    const pending=layout(ids,{},new Set([9,5]),new Set([10]),2,10,24);
    assert.deepEqual(pending,res);
    const groups=new Set(ids.map(i=>i===10?2:i===9||i===5?1:0));
    assert.equal(res.rules.filter(x=>x>=0).length,Math.max(0,groups.size-1));
    assert.equal(res.extent,Math.max(0,26*ids.length-2+10*res.rules.filter(x=>x>=0).length));
    assert.equal(res.start>=0,groups.has(1));
    if (groups.has(1)) assert.equal(res.end,res.extent);
    if (groups.has(2) && groups.has(1)) assert.ok(res.offsets[10]<res.start);
}
console.log("Focus recovery, explicit membership, ordering and 32 section layouts passed");

// Exercise actual QML, without a live desktop.
const grouping=method(task,"workspaceSections");
const make=(key,minimized=false)=>({key,windows:[{hwnd:key,minimized}]});
const tiles=[make(1),make(2)];
const run=(reg,old,middle,tiled,floats,fresh=false)=>{
    const r=grouping(reg,old,new Set(middle),new Set(tiled),new Set(floats),fresh);
    return [r.tiles.map(b=>b.key),r.middle.map(b=>b.key)];
};
const active=[...tiles,make(3),make(4,true)];
assert.deepEqual(run(active,[],[],[1,2],[3],true),[[1,2],[3,4]]);
assert.deepEqual(run([...tiles,make(3,true),make(4,true)],active,[3,4],[1,2],[]),[[1,2],[3,4]]);
assert.deepEqual(run(active,active,[3,4],[1,2],[3]),[[1,2],[3,4]]);
assert.deepEqual(run([make(1,true),...active.slice(1)],active,[3,4],[2],[3]),[[1,2],[3,4]]);
assert.deepEqual(run([make(1,true),...active.slice(1)],active,[3,4],[2],[3],true),[[2],[3,1,4]]);
assert.deepEqual(run(active,active,[3,4],[1,2,3],[]),[[1,2,3],[4]]);
assert.deepEqual(run(active,active,[3,4],[1],[2,3]),[[1],[2,3,4]]);
assert.deepEqual(run([...active,make(6)],active,[3,4],[1,2],[3,6]),[[1,2],[3,4,6]]);
assert.deepEqual(run(active,active,[3,4],[1,2],[]),[[1,2],[3,4]]);
assert.deepEqual(run([make(1,true),...active.slice(1)],active,[3,4],[1,2],[3],true),[[1,2],[3,4]]);
console.log("Float slot, minimize, restore, tile slot, workspace change and membership tests passed");

const order=method(task,"orderTiledButtons",{tileOrder:[1,2,3],tileSlots:[]});
assert.deepEqual(order([make(3),make(1),make(2)],true).map(b=>b.key),[1,2,3]);
const slots={tileOrder:[3,1,2],tileSlots:[1,2,3]};
const sorted=method(task,"orderTiledButtons",slots);
assert.deepEqual(sorted([make(1),make(2),make(3)],false).map(b=>b.key),[3,1,2]);
const minimizedSlots=method(task,"orderTiledButtons",{tileOrder:[3,1],tileSlots:[1,2,3]});
assert.deepEqual(minimizedSlots([make(1),make(2,true),make(3)],false).map(b=>b.key),[3,2,1]);
assert.deepEqual(layout([4,9],{},new Set([9]),new Set(),4,10,26).rules,[-1,33]);
assert.deepEqual(layout([4,8,9],{},new Set([9]),new Set([8]),4,10,26).rules,[33,73]);
const hotkeys=fs.readFileSync(require("node:path").join(__dirname,"../runtime/AltResize.ahk"),"utf8");
assert.deepEqual(Array.from(hotkeys.matchAll(/^\$#(\w+)::PadChord\("(\w+)", "(\w+)"\)/gm), m => m.slice(1)), [
    ["SC029","cycle","SC029"], ["1","add","1"], ["2","remove","2"]
]);
const chord = hotkeys.slice(hotkeys.indexOf("PadChord(action, key) {")).split(/\r?\n}/)[0];
assert.match(chord,/Critical\s+LeftWinTap\.cancel\(\)\s+if action = "cycle" \{\s+PadCycle\.step\(\)/);
assert.match(chord,/else \{\s+PadCycle\.finish\(\)\s+Critical "Off"\s+PadDispatch\(action\)/);
assert.match(chord,/Critical "Off"\s+KeyWait key\s*$/);
assert.match(hotkeys,/~\*LWin Up:: \{\s+Critical\s+cycled := PadCycle\.finish\(\)[^}]*if alone && !cycled/);
assert.doesNotMatch(hotkeys,/F23|PadKey|PadPress|PadClear|\*Backspace::|#Space::/i);
console.log("Scratchpad focus, hotkeys, stable geometry and tile order passed");

assert.ok(task.includes('property int sectionSpacing: 5'));
assert.deepEqual(layout([4,8,9],{},new Set([9]),new Set([8]),4,5,26).rules,[30.5,65.5]);
assert.ok(task.includes("iconMotion.confirm(collapsed)") && !task.includes("button.dip"));
for (const name of ["PowerMenu", "Systray"]) {
    assert.ok(widget(name).includes("CosmicFeedback"), name);
    assert.ok(!widget(name).includes("CosmicIconMotion"), name);
}
for (const name of ["Taskbar","PinnedApps"])
    assert.ok(widget(name).includes("CosmicIconMotion"), name);

// Layer and order must come from a single feed. Unclassified native rows
// are not evidence of a tile, even when the active HWND has already changed.
assert.equal((task.match(/KomorebiWorkspacesModel\s*\{/g)||[]).length,1);
const split = method(task,"splitLayers");
const mixed = split([{hwnd:1,floating:false},{hwnd:8,floating:true},{hwnd:2,floating:false},{hwnd:11}]);
assert.deepEqual(mixed.tiles.map(i=>i.hwnd),[1,2]);
assert.deepEqual(mixed.floats.map(i=>i.hwnd),[8]);
assert.deepEqual(run([make(5),make(7),make(3),make(1)],[],[],[1],[3,7],true),[[1],[3,7,5]]);
assert.deepEqual(run([make(5),make(7),make(3),make(1)],[],[],[1],[],true),[[1],[5,7,3]]);
assert.deepEqual(run([make(7),make(3),make(1)],[],[],[],[1,3,7],true),[[],[1,3,7]]);
const blend=method(task,"blendSections");
const sections=(t,f,p)=>{
    const ids=Array.from({length:t+f+p},(_,i)=>i);
    return layout(ids,{},new Set(ids.slice(t+f)),new Set(ids.slice(t,t+f)),4,5,26);
};
let frames=0;
for (const oldCount of [0,1,2,6]) for(const newCount of [0,1,2,6])
for (const oldFloat of [0,1,3]) for(const newFloat of [0,1,3])
for (const pads of [0,2]) {
    const a=sections(oldCount,oldFloat,pads),b=sections(newCount,newFloat,pads);
    for(let i=0;i<=100;i++) {
        const t=i/100, row=blend(a,b,t);
        for (let g=0;g<3;g++) {
            assert.ok(row.left[g]<=row.right[g]+1e-6);
            if(g===0)continue;
            assert.ok(row.right[g-1]<=row.left[g]+1e-6);
            const rule=row.rules[g-1];
            if(rule>=0)assert.ok(rule>=row.right[g-1]-1e-6 && rule<=row.left[g]+1e-6);
        }
        assert.ok(Math.abs(row.right[2]-(a.extent+(b.extent-a.extent)*t))<1e-6);
        frames++;
    }
}
console.log(frames,"section frames passed");
