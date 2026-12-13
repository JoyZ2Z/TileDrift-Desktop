"""Replay YASB activation, transient focus and clicks without changing any real window."""
import sys,os
from pathlib import Path
from types import SimpleNamespace as NS
from unittest.mock import patch
from contextlib import ExitStack
sys.path.append(str(Path(sys.argv[1]).resolve()))
from core.services.taskbar import apps, window_manager as wm
from core.utils.win32.bindings import user32
from core.utils.win32 import utils

actions=[]
def capture(op):
    return lambda h:actions.append((op,h))
class Window:
    is_active = False
    is_flashing = False
    def as_dict(self):
        return {"active":self.is_active}
windows={1:Window(),2:Window()}
store={}
mgr=NS(_windows=windows,window_updated=NS(emit=lambda h,d:store.update({h:d})),_add_window=lambda *a,**kw:None)
bar=NS(_windows=NS(windows=store))
def activate(h):
    global fg
    fg=h
    wm.TaskbarWindowManager._on_window_activated(mgr,h)
def click(h,op):
    actions.clear()
    apps.TaskbarApps.activate(bar,h)
    assert actions[0]==(op,h),(fg,store,actions,op)
fg=1
cloaked=False
minimized=False
def pid(h):
    return (1,os.getpid() if h in (8,9) else os.getpid()+1)
with ExitStack() as stack:
    for module in (user32,wm,apps):
        for key,func in [("GetForegroundWindow",lambda:fg),("get_window_thread_process_id",pid),
                         ("IsWindowVisible",lambda h: True)]:
            if hasattr(module,key):
                stack.enter_context(patch.object(module,key,func))
    for module in (apps,utils):
        if hasattr(module,'is_window_cloaked'):
            stack.enter_context(patch.object(module,'is_window_cloaked',lambda h:cloaked))
    stack.enter_context(patch.multiple(apps,IsWindow=lambda h:True,IsIconic=lambda h:minimized,
        resolve_base_and_focus=lambda h:(h,h),is_owner_root_active=lambda h:fg==h,window_can_minimize=lambda h:True,
        show_window=capture("show"),set_foreground=capture("focus"),minimize_window=capture("min"),restore_window=capture("restore"),
        QTimer=NS(singleShot=lambda delay,fn:fn())))
    activate(1)
    activate(8) # YASB popup
    activate(0) # popup closes
    activate(9) # empty bar
    click(1,"min")
    click(2,"show")
    minimized=True
    click(1,"restore")
    minimized=False
    cloaked=True
    click(1,"show")
    cloaked=False
    fg=2 # click before the shell event for another app arrives
    click(1,"show")
    activate(2)
    activate(9)
    click(1,"show")
    click(2,"min")
    activate(7) # unrelated application
    activate(9)
    click(2,"show")
print("PASS popup, empty bar, minimized, cloaked, stale event and external application")
