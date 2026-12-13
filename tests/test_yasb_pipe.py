"""Test the listener against a local test peer with no desktop commands."""
import sys,time,threading
from types import SimpleNamespace as NS
from unittest.mock import patch
from pathlib import Path
sys.path.append(str(Path(sys.argv[1]).resolve()))
from PyQt6.QtCore import Qt,QCoreApplication
from core.services.komorebi import event_listener as el
app=QCoreApplication([])
for mode in ("timeout", "stop", "handoff"):
    calls,clients=[],[]
    connected=threading.Event()
    ready=threading.Event()
    def subscribe(name):
        calls.append(name)
        ready.set()
        if mode=="handoff" or len(calls)>1:
            p=open("\\\\.\\pipe\\"+name,"wb",buffering=0)
            clients.append(p)
            p.write(b'{"state":{"revision":1},"event":{"type":"Init"}}')
        return b"Komorebi subscription timed out.",NS(returncode=1)
    listener=el.KomorebiEventListener("ybar-test")
    listener._komorebic=NS(wait_until_subscribed_to_pipe=subscribe)
    listener.state_changed.connect(lambda v:connected.set() if v and v.get("revision")==1 else None,Qt.ConnectionType.DirectConnection)
    with patch.object(el,"is_process_running",return_value=True):
        start=time.monotonic()
        try:
            listener.start()
            assert ready.wait(2)
            if mode=="stop":
                time.sleep(.08)
            else:
                assert connected.wait(3.5)
            assert len(set(calls))==len(calls)==(2 if mode=="timeout" else 1)
        finally:
            stopping=time.monotonic()
            listener.stop()
            assert listener.wait(1500)
            for f in clients:
                f.close()
        print(mode,len(calls),"elapsed ms",round(1000*(stopping-start)),"shutdown ms",round(1000*(time.monotonic()-stopping)))
        assert listener.pipe is None
