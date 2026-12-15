"""Replay unmodified live listener/feed methods in memory. No GUI, pipe or command."""
import ast,json,logging,ctypes,os
from pathlib import Path
from types import SimpleNamespace as NS
folder=Path(__file__).resolve().parents[1]/'patches/yasb'
def method(file, name):
    tree=ast.parse((folder/(file+'.py')).read_text(encoding='utf-8-sig'))
    node,=[m for m in ast.walk(tree) if isinstance(m,ast.FunctionDef) and m.name==name]
    node.decorator_list=[]
    env=dict(uuid=__import__("uuid"), os=os,logger=logging,json=json,logging=logging,create_string_buffer=ctypes.create_string_buffer,
             as_node=lambda x:x if isinstance(x,dict) else None,as_list=lambda x:x if isinstance(x,list) else None)
    exec(compile(ast.Module([node],type_ignores=[]),file,'exec'),env)
    return env[name]
listen=method('event_listener','_listen')
receive=method('workspaces','_receive')
def run(phases,active=None):
    result=[]
    feed=NS(_stopping=False,_closed=False,_users=1,state=None,viewport_state=None,
            _commit_target=None,_publish=NS(isActive=lambda:True))
    def emit(value):
        receive(feed,value)
        result.append((feed.viewport_state or {}).get('i'))
    inputs=iter(enumerate(phases))
    def read(*_):
        pair=next(inputs,None)
        if pair is None:
            obj._app_running=False
            return None
        i,phase=pair
        ev={'type':'PanGesture','content':phase} if phase else {'type':'FocusChange'}
        return json.dumps({'event':ev,'state':{'monitors':{'elements':[{}]},'i':i,**({'pan_active':active[i]} if active is not None else {})}}).encode()
    obj=NS(_pipe_prefix="test",buffer_size=128,_app_running=True,pipe=1,_create_pipe=lambda:None,
           _wait_until_komorebi_online=lambda:None,_close_pipe=lambda:None,
           _read_message=read,state_changed=NS(emit=emit))
    listen(obj)
    print(phases,'visible viewport revisions, then disconnect:',result)
    return result
for phase in ('End','Cancel'):
    assert run([None,'Begin',phase,None])==[0,0,2,3,None]
assert run([None,'Begin',None,None])==[0,0,0,0,None]
assert run([None,'Begin',None,'Begin','End'])==[0,0,0,0,4,None]
# A new snapshot repairs a lost terminal event without unfreezing mid-gesture.
assert run([None,'Begin',None,None],[False,True,True,False])==[0,0,0,3,None]
assert run([None,None,None],[False,True,False])==[0,0,2,None]

# Replay a missing gesture commit, a healthy stream, and a newer snapshot
# which overtakes the off-thread query.
position = method("workspaces", "_workspace_position")
note = method("workspaces", "note_workspace_commit")
recover = method("workspaces", "_recover_commit")
def snapshot(desk, pan=False):
    return dict(monitors=dict(focused=0, elements=[dict(workspaces=dict(
        focused=desk, elements=[{}, {}, {}]))]), pan_active=pan)
for case in ("healthy", "lost", "cancelled", "overtaken", "closed", "reversed", "replaced"):
    actions, answers = [], []
    timer = NS(start=lambda:actions.append("arm"), stop=lambda:actions.append("cancel"),
               isActive=lambda:False)
    listener = NS(stop=lambda:actions.append("resubscribe"))
    feed = NS(state=snapshot(0),viewport_state=None,_closed=False,_users=1,_stopping=False,
              _commit_target=None,_commit_timeout=timer,_querying_commit=False,_commit_revision=0,_listener=listener,
              _publish=NS(isActive=lambda:True),client=NS(query_state=lambda:None))
    feed._receive = lambda value: receive(feed,value)
    for func in (note, recover, receive):
        func.__globals__["_workspace_position"] = position
    recover.__globals__["run_in_worker"] = lambda query, done, _: answers.append(done)
    note(feed,1)
    assert feed._commit_target == (0,1) and actions == ["arm"]
    if case == "healthy":
        receive(feed,snapshot(1))
    recover(feed)
    if case == "healthy":
        assert not answers and actions == ["arm","cancel"]
        continue
    assert len(answers) == 1
    if case == "overtaken":
        receive(feed,snapshot(2))
    if case == "closed":
        feed._closed = True
    if case == "reversed":
        note(feed, 2)  # workspace 1 -> 0, before the query for 0 -> 1 returns
        assert feed._commit_target is None
    if case == "replaced":
        note(feed, 3)  # a second forward swipe
        assert feed._commit_target == (0, 2)
    answers[0](snapshot(0 if case == "cancelled" else 1),"")
    expected = {"lost":1,"cancelled":0,"overtaken":2,"closed":0,"reversed":0,"replaced":0}[case]
    assert position(feed.state)[1] == expected
    assert ("resubscribe" in actions) == (case == "lost")
    if case == "replaced":
        recover(feed)
        answers[1](snapshot(2), "")
        assert position(feed.state)[1] == 2 and actions.count("resubscribe") == 1
assert position(snapshot(-1)) is None
assert position(snapshot(3)) is None
print("Gesture commit recovery, reversal, stale callbacks and shutdown passed")

project = method("workspaces", "_stack_snapshot")
ring = lambda *a: {"elements": list(a), "focused": len(a) - 1}
desk = {"containers": ring({"windows":ring({"hwnd":1},{"hwnd":2})}), "floating_windows":ring({"hwnd":5})}
assert project(desk)==dict(stackSize=2,stackIndex=1,tiledHwnd=2,floatCount=1)
desk["monocle_container"]={"windows":ring({"hwnd":3})}
assert project(desk)["tiledHwnd"]==3
assert project({})==dict(stackSize=0,stackIndex=-1,tiledHwnd=0,floatCount=-1)
assert project({"floating_windows":ring()})["floatCount"]==0
print("Stack snapshots: regular, monocle, missing and empty passed")

# Subscription timeout on CLI exit need not mean the server missed the request.
subscribe = method("event_listener", "_wait_until_komorebi_online")
for failures, expected in [(0, []), (2, [0.25, 0.5]), (7, [0.25, 0.5, 1, 2, 4, 5, 5])]:
    running = iter([False] * failures + [True])
    subscribe.__globals__["is_process_running"] = lambda _: next(running)
    waits, connects = [], []
    listener = NS(_app_running=True, pipe=7, pipe_name="test",
                  _stop_event=NS(wait=waits.append),
                  _komorebic=NS(wait_until_subscribed_to_pipe=lambda _: (b"Komorebi subscription timed out.", NS(returncode=1))),
                  _connect_pipe=lambda p: connects.append(p) or True)
    subscribe(listener)
    assert waits == expected and connects == [7]

wait = method("event_listener", "_wait")
for result in [0, 1, 258]:
    events = []
    wait.__globals__.update(
        HANDLE=ctypes.c_void_p, INFINITE=0xffffffff, WAIT_OBJECT_0=0, WAIT_FAILED=0xffffffff,
        WaitForMultipleObjects=lambda n, h, all_, timeout: events.append(timeout) or result,
        byref=lambda ref: ref, CancelIoEx=lambda p, o: events.append("cancel"),
        GetOverlappedResult=lambda p, o, block: events.append("drain"))
    listener = NS(_io_event=1, _wake=2, _app_running=result != 1)
    try:
        assert wait(listener, 7, None, connecting=True) == (result == 0)
        assert result != 258
    except TimeoutError:
        assert result == 258
    assert events == ([2500] if not result else [2500, "cancel", "drain"])
print("Subscription handoff, backoff, cancellation and timeout passed")

pad_icons = method("workspaces", "_pad_icons")
pad_icons.__globals__["window_icon_url"] = lambda h,rev: (h,rev)
icons = pad_icons([8,9,9,0,None,False], [({"hwnd":9},True),({"hwnd":10},True)], 3)
assert [(i["hwnd"],i["hidden"]) for i in icons]==[(8,True),(9,False)]

# No retry storms on failure, queued callbacks after shutdown or orphan tray timers.
finished = method("workspaces", "_finished")
for stopping,closed,users,expected in [(False,False,1,["disconnect","retry"]), (False,True,1,[]),
                                      (True,False,1,["handoff"]), (False,False,0,[])]:
    events = []
    obj=NS(_listener=None,_stopping=stopping,_closed=closed,_users=users,
        _receive=lambda _:events.append("disconnect"),_restart=NS(start=lambda:events.append("retry")),
        _start=lambda:events.append("handoff"))
    finished(obj)
    assert events==expected
watch = method("systray_model", "_watch_menu")
ticks = []
tray = NS(_menu_pid=1,_menu_missing_since=None,_end_menu=lambda:ticks.append(now))
watch.__globals__.update(time=NS(monotonic=lambda:now), foreground_pid=lambda:None, menu_shown=lambda _:False)
for now in (0,0.1,1.99,2.01):watch(tray)
assert ticks==[2.01]
print("Scratchpad membership, lifecycle backoff, shutdown and lost foreground passed")

# A workspace icon must carry its own layer for active AND passive rows.
read_icons = method("workspaces", "_icons")
read_icons.__globals__.update(IconService=NS(instance=lambda: NS(revision=2)),
                              window_icon_url=lambda h,rev: str(h))
options = dict(enabledActive=True, enabledPopulated=True)
model = NS(setting=lambda name: options)
pairs = [({"hwnd": 1}, False), ({"hwnd": 4}, True), ({"hwnd": 9}, True)]
for active in [True, False]:
    icons = read_icons(model, pairs, active)
    assert [(i["hwnd"],i["floating"]) for i in icons] == [(1, False),(4, True),(9, True)]
options["hideFloating"] = True
assert [i["hwnd"] for i in read_icons(model,pairs,True)] == [1]
print("Icon layer snapshots: active, inactive and filtered passed")

# Include both sides of the minimize event and keep the global pad out of ownership.
owners = method("workspaces", "_window_owners")
snap = {"monitors": ring({"workspaces": ring(
    {"floating_windows": ring({"hwnd": 6}, {"hwnd": 99})},
    {"minimized_origins": {"7": "Floating", "8": "Tiling", "bad": "Floating"}})},
    {"workspaces": ring({"minimized_origins": {"9": "Floating"}})}), "scratchpad": [99]}
assert dict(owners(snap, 0)[0]) == {6: 0, 7: 1, 9: -1}
assert dict(owners(snap, 1)[0]) == {6: -1, 7: -1, 9: 0}
assert owners({}, 0) == ([], {})
print("Minimized float ownership, other monitors, tiled and pad exceptions passed")

mixed = {"minimized_origins":{"11":{"Tiling":2},"8":{"Tiling":0},"12":"Floating","bad":{"Tiling":4}},
         "containers":ring({"windows":ring({"hwnd":22})})}
state = {"monitors":ring({"workspaces":ring({},mixed)}), "scratchpad":[99]}
homes, slots = owners(state,0)
assert dict(homes)=={8:1,11:1,12:1,22:1}
assert slots=={1:[[8,0],[11,2]]}
assert owners(state,1)[1]=={}
print("Mixed detached layers, sorted tile slots and legacy state passed")
