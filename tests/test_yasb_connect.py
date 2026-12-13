"""Run with -I -B, pinned build venv and a staged YASB library. No real IPC or GUI."""
from pathlib import Path
import sys
from types import SimpleNamespace as NS
from unittest.mock import patch, Mock
import subprocess

sys.path.append(str(Path(sys.argv[1]).resolve()))
from core.services.komorebi import event_listener as el, workspaces as ws, client
from core.bar.manager import BarManager

def retry():
    # A delayed peer must never be able to open the next attempt's pipe.
    calls, delays, closed = [], [], []
    def attempt():
        calls.append(obj.pipe_name)
        if len(calls) != 6:
            raise TimeoutError("cold start")
    def read(*args):
        if obj._first_snapshot:
            return b'{"event":{"type":"Window"},"state":{"ok":true}}'
        return None
    def pause(delay):
        delays.append(delay)
        return len(delays) == 7
    obj=NS(_pipe_prefix="test",buffer_size=128,_app_running=True,pipe=1,_create_pipe=lambda:None,
           _wait_until_komorebi_online=attempt,_close_pipe=lambda:closed.append(obj.pipe_name),
           _read_message=read,state_changed=NS(emit=lambda state:None),_stop_event=NS(wait=pause))
    with patch.object(el.logging, "exception"),patch.object(el.logging, "warning"):
        el.KomorebiEventListener._listen(obj)
    print("Delays",delays)
    assert delays == [.25,.5,1,2,3,.5,.25]
    assert closed == calls and len(set(calls)) == 7

def subscribe():
    obj=NS(_timeout_secs=.5,_komorebic_path="test")
    with patch.object(client.subprocess,"run",side_effect=subprocess.TimeoutExpired(["test"],.5)) as run:
        msg,proc=client.KomorebiClient.wait_until_subscribed_to_pipe(obj,"name")
        assert run.call_args.kwargs["timeout"] == 1.25 and obj._timeout_secs == .5
    obj=NS(_app_running=True,pipe_name="test",pipe=42,_komorebic=NS(wait_until_subscribed_to_pipe=lambda name:(msg,proc)),
           _io_event=1,_wake=2,_connect_pipe=lambda pipe:True)
    with patch.object(el,"is_process_running",return_value=True):
        el.KomorebiEventListener._wait_until_komorebi_online(obj)
    with patch.object(el,"WaitForMultipleObjects",return_value=0) as wait:
        assert el.KomorebiEventListener._wait(obj,42,None,connecting=True)
        assert wait.call_args.args[-1] == 800
        assert el.KomorebiEventListener._wait(obj,42,None)
        assert wait.call_args.args[-1] == el.INFINITE

def boot():
    for enabled,widget,required in [(True,"CosmicWorkspaces",True),(False,"CosmicWorkspaces",False),(True,"Clock",False)]:
        for failure in [False,True]:
            events=[]
            def init():
                events.append("build")
                if failure:
                    raise ValueError("intentional")
            obj=NS(config=NS(bars={"test":NS(enabled=enabled,widgets={"left":[widget]})}),_build_bars=init)
            feed=NS(acquire=lambda:events.append("acquire"),release=lambda:events.append("release"))
            with patch.object(ws,"workspace_feed",return_value=feed):
                try:
                    BarManager.initialize_bars(obj)
                    assert not failure
                except ValueError:
                    assert failure
            assert events == (["acquire","build","release"] if required else ["build"]),events

retry()
subscribe()
boot()
print("PASS retry cap/reset, timeout handoff, close, shared startup and error cleanup")
