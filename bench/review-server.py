#!/usr/bin/env python3
"""Browser version of the blind review (same sheet, key, and answers file as bench/review.py).

  python3 bench/review.py prepare --set wispr-holdout --runs local-data/bench/holdout
  python3 bench/review-server.py --set wispr-holdout        # http://127.0.0.1:8765

Listens on 127.0.0.1 only. Audio and text never leave this Mac. Options are shuffled and unlabeled;
the configuration behind each letter is looked up only when an answer is saved.
"""
import argparse, json
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path

DATA = Path(__file__).resolve().parent.parent / "local-data/bench/review"
PAGE = """<!doctype html><meta charset=utf-8><title>LocalFlow blind review</title>
<style>
body{font:15px -apple-system,system-ui;background:#111;color:#eee;max-width:860px;margin:24px auto;padding:0 16px}
.opt{border:1px solid #333;border-radius:10px;padding:12px 14px;margin:12px 0;background:#1a1a1a}
.text{white-space:pre-wrap;line-height:1.5;margin:6px 0 10px}
label{margin-right:14px;cursor:pointer} button{font:inherit;padding:8px 16px;border-radius:8px;border:0;background:#cf4;color:#000;cursor:pointer}
.muted{color:#999;font-size:13px} input[type=text]{width:60%;background:#222;color:#eee;border:1px solid #444;border-radius:6px;padding:4px 8px}
</style>
<h2>Blind review <span id=progress class=muted></span></h2>
<p class=muted>Listen, then mark each option: <b>Ready</b> = paste as is · <b>Needs edit</b> = you'd fix something · <b>Meaning changed</b> = says something you didn't. Options are shuffled; identical outputs are merged.</p>
<div id=clip></div>
<script>
let rows=[], done=new Set(), i=0;
const verdicts=[["ready","Ready"],["edit","Needs edit"],["meaning","Meaning changed"]];
async function load(){const r=await (await fetch('/api/sheet')).json(); rows=r.rows; done=new Set(r.done); next();}
function pending(row){return Object.keys(row.options).filter(l=>!done.has(row.clip+'|'+l));}
function next(){
  while(i<rows.length && pending(rows[i]).length==0) i++;
  const left=rows.filter(r=>pending(r).length).length;
  document.getElementById('progress').textContent=`· ${rows.length-left}/${rows.length} clips done`;
  const el=document.getElementById('clip');
  if(i>=rows.length){el.innerHTML='<h3>All done. Run python3 bench/score.py --sets wispr-holdout --runs local-data/bench/holdout</h3>';return;}
  const row=rows[i];
  let h=`<p class=muted>${row.duration.toFixed(1)} s</p><audio controls autoplay src="/audio/${row.clip}"></audio>`;
  for(const l of pending(row)){
    h+=`<div class=opt><b>${l}</b><div class=text></div>`+verdicts.map(([v,t])=>`<label><input type=radio name=${l} value=${v}> ${t}</label>`).join('')+
       ` <input type=text placeholder="note (optional)" id=note-${l}></div>`;
  }
  h+=`<button onclick=save()>Save and next</button>`;
  el.innerHTML=h;
  el.querySelectorAll('.text').forEach((d,k)=>d.textContent=row.options[pending(row)[k]]);
}
async function save(){
  const row=rows[i], answers=[];
  for(const l of pending(row)){
    const c=document.querySelector(`input[name=${l}]:checked`);
    if(!c){alert('Mark every option first.');return;}
    answers.push({clip:row.clip,letter:l,verdict:c.value,note:document.getElementById('note-'+l).value});
  }
  let r; try { r=await fetch('/api/answer',{method:'POST',headers:{'Content-Type':'application/json'},body:JSON.stringify(answers)}); } catch(e) {}
  if(!r||!r.ok){alert('Could not save these answers (server said '+(r?r.status:'no response')+'). Nothing was lost on this page; fix the server and press Save again.');return;}
  answers.forEach(a=>done.add(a.clip+'|'+a.letter)); i++; next();
}
load();
</script>"""


def make_handler(name: str, port: int):
    sheet_path, key_path, answers_path = (DATA / f"{name}-{s}" for s in ("sheet.jsonl", "key.json", "answers.jsonl"))
    rows = [json.loads(l) for l in open(sheet_path)]
    rows.sort(key=lambda r: (r["duration"] > 15, r["duration"]))  # the ≤15 s target set first
    by_clip = {r["clip"]: r for r in rows}
    key = json.loads(key_path.read_text())

    class Handler(BaseHTTPRequestHandler):
        def log_message(self, *args):
            pass

        def send(self, body: bytes, kind: str, status: int = 200):
            self.send_response(status)
            self.send_header("Content-Type", kind)
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)

        def trusted(self) -> bool:
            # Only this machine's own page: reject other Host names (DNS rebinding) and cross-site answer posts.
            host_ok = self.headers.get("Host", "") in (f"127.0.0.1:{port}", f"localhost:{port}")
            origin = self.headers.get("Origin")
            # Any loopback origin is this Mac (a local preview proxy has its own port); other sites are refused.
            origin_ok = origin is None or __import__("re").fullmatch(r"http://(127\.0\.0\.1|localhost)(:\d+)?", origin) is not None
            if not host_ok or (self.command == "POST" and not origin_ok):
                self.send(b"forbidden", "text/plain", 403)
                return False
            return True

        def do_GET(self):
            if not self.trusted():
                return
            if self.path == "/":
                return self.send(PAGE.encode(), "text/html; charset=utf-8")
            if self.path == "/api/sheet":
                done = [f"{a['clip']}|{a['letter']}" for a in map(json.loads, open(answers_path))] if answers_path.exists() else []
                public = [{"clip": r["clip"], "duration": r["duration"], "options": r["options"]} for r in rows]
                return self.send(json.dumps({"rows": public, "done": done}).encode(), "application/json")
            if self.path.startswith("/audio/") and self.path[7:] in by_clip:
                return self.send(Path(by_clip[self.path[7:]]["audio"]).read_bytes(), "audio/wav")
            self.send(b"not found", "text/plain", 404)

        def do_POST(self):
            if not self.trusted():
                return
            if self.path != "/api/answer":
                return self.send(b"not found", "text/plain", 404)
            answers = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
            with open(answers_path, "a") as out:
                for a in answers:
                    if a["clip"] not in key or a["letter"] not in key[a["clip"]] or a["verdict"] not in ("ready", "edit", "meaning"):
                        continue
                    for config in key[a["clip"]][a["letter"]]:
                        out.write(json.dumps({"clip": a["clip"], "letter": a["letter"], "config": config, "verdict": a["verdict"], "note": a.get("note", "")}) + "\n")
            answers_path.chmod(0o600)
            self.send(b"{}", "application/json")

    return Handler


if __name__ == "__main__":
    p = argparse.ArgumentParser()
    p.add_argument("--set", required=True)
    p.add_argument("--port", type=int, default=8765)
    a = p.parse_args()
    print(f"Blind review for {a.set}: http://127.0.0.1:{a.port}")
    ThreadingHTTPServer(("127.0.0.1", a.port), make_handler(a.set, a.port)).serve_forever()
