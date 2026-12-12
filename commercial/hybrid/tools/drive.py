"""Drive the engine as a child process over the same JSON-lines IPC Swift uses.

Usage: drive.py OP JSON [OP JSON ...]   e.g. drive.py objective '{"text":"open Safari and go to YouTube"}'
Prints responses and a compact event summary. Forwards pointer events to the
real ThozhaPointer helper when THOZHA_POINTER is set, as Swift would.
"""
import json, os, subprocess, sys, threading, time

HERE = os.path.dirname(os.path.abspath(__file__))
PY = os.environ.get("THOZHA_PY", sys.executable)
p = subprocess.Popen([PY, "-m", "thozha_engine.server"], cwd=os.path.join(HERE, "..", "engine"),
                     stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True, bufsize=1)
ptr = subprocess.Popen([os.environ["THOZHA_POINTER"]], stdin=subprocess.PIPE, stdout=subprocess.DEVNULL, text=True) if os.environ.get("THOZHA_POINTER") else None
pending, events = {}, []
def reader():
    for line in p.stdout:
        m = json.loads(line)
        if "event" in m:
            e = m["event"]; events.append(e)
            if e["type"] == "pointer" and ptr:
                ptr.stdin.write(json.dumps(e["cmd"]) + "\n"); ptr.stdin.flush()
            elif e["type"] not in ("level", "pointer"):
                print("  event", json.dumps(e)[:220], flush=True)
        else:
            pending[m["id"]] = m
threading.Thread(target=reader, daemon=True).start()
args = sys.argv[1:]
for i in range(0, len(args), 2):
    rid = str(i)
    req = {"id": rid, "op": args[i], **json.loads(args[i + 1])}
    t0 = time.perf_counter()
    p.stdin.write(json.dumps(req) + "\n"); p.stdin.flush()
    while rid not in pending:
        time.sleep(0.01)
    r = pending[rid]
    with open(os.environ.get("RESULTS", "/tmp/drive-results.jsonl"), "a") as f:
        f.write(json.dumps({"op": args[i], "req": json.loads(args[i + 1]), "wall_s": round(time.perf_counter()-t0, 3), "response": r}, ensure_ascii=False) + "\n")
    print(f"RESULT {args[i]} ({time.perf_counter()-t0:.2f}s):", json.dumps(r.get("result", r.get("error")), ensure_ascii=False)[:900], flush=True)
wait = float(os.environ.get("WAIT", "0"))
time.sleep(wait)
print("pointer events:", sum(1 for e in events if e["type"] == "pointer"))
if ptr:
    time.sleep(1.5); ptr.stdin.write('{"cmd":"quit"}\n'); ptr.stdin.flush()
p.stdin.close(); p.terminate()
