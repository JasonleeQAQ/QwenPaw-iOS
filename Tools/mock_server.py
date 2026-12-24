#!/usr/bin/env python3
"""本地模拟 QwenPaw 服务器，仅监听 127.0.0.1，用于联调与回归，不含任何真实数据。

用法：python3 -I Tools/mock_server.py [--port 8099] [--cut 5]
测试账号：tester / tester-pass（只对本模拟服务器有效）
--cut 秒：流在这么久没有输出时被切断，模拟反向代理的读超时。

首条消息包含下列关键字时触发对应场景：
  长任务  工具静默 12 秒          审批  等待审批          失败  返回 failed
  很长    输出长文，便于测试停止  图片  返回服务器图片
"""
import argparse, base64, copy, json, queue, re, struct, threading, time, uuid, zlib
from datetime import datetime, timedelta, timezone
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import parse_qs, unquote, urlparse

ap = argparse.ArgumentParser()
ap.add_argument("--port", type=int, default=8099)
ap.add_argument("--cut", type=float, default=5)
A = ap.parse_args()
TOKEN = "mock-" + uuid.uuid4().hex
LOCK = threading.RLock()
now = lambda d=0: (datetime.now(timezone.utc) - timedelta(days=d)).isoformat()


def png(w=320, h=200):
    raw = b"".join(b"\0" + bytes(c for x in range(w) for c in (90 + x * 120 // w, 82 + y * 100 // h, 224)) for y in range(h))
    chunk = lambda t, d: struct.pack(">I", len(d)) + t + d + struct.pack(">I", zlib.crc32(t + d))
    return b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", w, h, 8, 2, 0, 0, 0)) + chunk(b"IDAT", zlib.compress(raw)) + chunk(b"IEND", b"")


FILES = {"/data/media/示例 图.png": png()}
CHATS, MSGS, RUNS, APPROVALS, RULES = {}, {}, {}, {}, []
STATS = {"user_turns": 0, "reattach": 0, "cuts": 0}
SLOT = {"provider_id": "mock", "model": "mock-large"}
CONFIG = {"max_iters": 100, "shell_command_timeout": 60.0, "approval_level": "AUTO", "llm_backoff_base": 1.5, "auto_title_config": {"enabled": True, "future_key": [1, None, 2.5]}, "shell_command_executable": None, "unknown_future_field": {"k": "v"}}
SKILLS = [{"name": f"skill-{i}", "description": f"示例技能 {i}", "source": "builtin", "enabled": i % 2 == 0} for i in range(4)]
TOOLS = [{"name": n, "description": d, "enabled": True} for n, d in [("execute_shell_command", "执行命令"), ("read_file", "读取文件"), ("browser", "浏览器")]]
MCP = [{"key": "demo", "name": "Demo MCP", "enabled": True, "transport": "sse", "headers": {"Authorization": "MOCK-SECRET"}, "env": {"K": "MOCK-SECRET"}}]
CRON = [{"id": "job1", "name": "每日摘要", "enabled": True, "schedule": {"type": "cron", "cron": "0 9 * * *", "run_at": None, "timezone": "Asia/Shanghai"}, "task_type": "agent", "text": None, "request": {"input": [{"role": "user", "content": [{"type": "text", "text": "汇总今天的新闻"}]}], "session_id": "s1", "user_id": "default", "future": {"k": 1}}, "dispatch": {"type": "channel", "channel": "console", "target": {"user_id": "default", "session_id": "s1"}, "meta": {"x": [1, 2.5]}}, "runtime": {"timeout_seconds": 120}}]
MODELS = [{"id": "mock", "name": "Mock", "enabled": True, "models": [{"id": "mock-large", "name": "Mock Large"}, {"id": "mock-mini", "name": "Mock Mini"}], "extra_models": [{"id": f"extra-{i}", "name": f"Extra {i}"} for i in range(120)]},
          {"id": "router", "name": "OpenRouter", "enabled": True, "models": [{"id": "lab/router-1", "name": "Router 1"}], "extra_models": []},
          {"id": "ollama", "name": "Ollama", "enabled": True, "is_local": True, "models": [{"id": "local:3b", "name": "local:3b"}], "extra_models": []}]

MD = """## 示例回复

这是一段 **Markdown** 正文，包含 `行内代码` 和[链接](https://example.com)。

1. 第一项
2. 第二项
   - 嵌套项

```swift
func greet(_ name: String) -> String {
    "你好，\\(name)！这一行特意写得很长，用来确认代码块可以横向滚动而不是折行"
}
```

| 项目 | 说明 | 数量 | 备注 |
|---|:---:|---:|---|
| 甲 | 居中内容 | 12 | 表格可以横向滚动 |
| 乙 | 另一行 | 3456 | 数字右对齐 |

> 引用一段话。

- [x] 已完成
- [ ] 未完成
"""


def add_chat(name, days=0, pinned=False, channel="console", messages=(), agent="default", group="default"):
    cid = str(uuid.uuid4())
    CHATS[cid] = {"id": cid, "session_id": f"s-{cid[:8]}", "user_id": "default", "channel": channel, "name": name, "pinned": pinned, "status": "idle", "archived_at": None, "group_id": group, "_agent": agent, "created_at": now(days), "updated_at": now(days), "meta": {}}
    MSGS[cid] = list(messages)
    return cid


def msg(role, content, type_="message", turn=None, client=None, mid=None):
    meta = {"qwenpaw_transcript_position": {"turn_id": turn or uuid.uuid4().hex}}
    if client:
        meta["metadata"] = {"qwenpaw_client_message_id": client}
    return {"id": mid or "h" + uuid.uuid4().hex, "object": "message", "type": type_, "role": role, "status": "completed", "content": content, "metadata": meta}


text = lambda s: [{"type": "text", "text": s}]
hist = []
for i in range(1, 13):
    t = uuid.uuid4().hex
    hist += [msg("user", text(f"历史问题 {i}"), turn=t), msg("assistant", text(f"历史回答 {i}。\n\n" + "这是一段较长的历史内容，用来撑开滚动区域。" * 6), turn=t)]
add_chat("示例：历史分页", 0, True, messages=hist)
add_chat("昨天的会话", 1, messages=[msg("user", text("你好")), msg("assistant", text(MD))])
add_chat("选择文字示例", 2, messages=[msg("user", text("怎么做")), msg("assistant", text("## 要注意两点\n\n1. **光接搜索不够：** 搜到之后还要有行情，两个要一起做。\n2. **搜得到不等于打得开：** 有些品种没有权限，要直接提示，不能只留一张空图。\n\n## 我建议这样做\n\n- 搜索时，**先显示自己的结果，再补上外部的**，后者标明来源。\n- 已经好用的照旧，只有点了外部结果才从外部取行情。\n   - 嵌套说明一行\n- 加一个总开关，出问题时关掉。\n\n这样**基本不用再手动添加**，被封也不影响原有行情。\n\n```sh\necho code\n```\n\n结尾一句。"))])
add_chat("来自钉钉", 3, channel="dingtalk", messages=[msg("user", text("你好")), msg("assistant", text("你好！"))])
add_chat("上个月的会话", 20)
add_chat("工作分组的会话", 2, group="work")


def tool_pair(turn, name, args, out, state="success"):
    c = uuid.uuid4().hex
    return [msg("assistant", [{"type": "data", "data": {"call_id": c, "name": name, "arguments": json.dumps(args)}}], "plugin_call", turn),
            msg("tool", [{"type": "data", "data": {"call_id": c, "name": name, "output": out, "state": state}}], "plugin_call_output", turn)]


tt, sh = uuid.uuid4().hex, "execute_shell_command"
add_chat("连续工具", 2, messages=[
    msg("user", text("看看服务器上的日志"), turn=tt), msg("assistant", text("先确认目录。"), "reasoning", tt),
    *tool_pair(tt, sh, {"command": "cd /app/working/workspaces/default; ls -la *.json 2>/dev/null | head"}, "a.json"),
    msg("assistant", text("\n\n"), turn=tt), *tool_pair(tt, sh, {"command": "ls /app/logs"}, "app.log"),
    msg("assistant", text("\n"), turn=tt), *tool_pair(tt, "memory_search", {"query": "日志 位置"}, "无"),
    *tool_pair(tt, sh, {"command": "cat /app/logs/missing.log"}, "No such file", "error"),
    msg("assistant", text("再看看主日志。"), turn=tt), *tool_pair(tt, "read_file", {"file_path": "/app/logs/app.log"}, "ok"),
    msg("assistant", text("日志正常，没有报错。"), turn=tt)])
add_chat("代码助手的会话", 1, agent="coder")

SEED = copy.deepcopy((CHATS, MSGS))


class Run:
    def __init__(self, cid, user_text, client):
        self.cid, self.text, self.client = cid, user_text, client
        self.turn = "turn_" + uuid.uuid4().hex
        self.log, self.subs, self.done, self.stopped = [], [], False, threading.Event()
        self.saved = []
        threading.Thread(target=self.main, daemon=True).start()

    def emit(self, e):
        with LOCK:
            self.log.append(e)
            for q in self.subs:
                q.put(e)

    def pause(self, s):
        if self.stopped.wait(s):
            raise InterruptedError

    def say(self, body, kind="message", step=0.03, size=6):
        mid = "msg_" + uuid.uuid4().hex
        m = {"object": "message", "id": mid, "type": kind, "role": "assistant", "status": "in_progress", "content": []}
        self.emit(m)
        sofar = ""
        rec = msg("assistant", text(""), kind, self.turn)
        self.saved.append(rec)
        for i in range(0, len(body), size):
            sofar += body[i:i + size]
            rec["content"] = text(sofar)
            self.emit({"object": "content", "type": "text", "delta": True, "msg_id": mid, "text": body[i:i + size]})
            self.pause(step)
        self.emit({"object": "content", "type": "text", "delta": False, "msg_id": mid, "text": body})
        self.emit({**m, "status": "completed", "content": text(body)})

    def tool(self, name, args, work):
        call, a, b = uuid.uuid4().hex, "msg_" + uuid.uuid4().hex, "msg_" + uuid.uuid4().hex
        s = json.dumps(args, ensure_ascii=False)
        self.emit({"object": "message", "id": a, "type": "plugin_call", "role": "assistant", "status": "in_progress", "content": []})
        self.emit({"object": "content", "type": "data", "delta": True, "msg_id": a, "data": {"call_id": call, "name": name, "arguments": ""}})
        for i in range(0, len(s), 9):
            self.emit({"object": "content", "type": "data", "delta": True, "msg_id": a, "data": {"arguments": s[i:i + 9]}})
        done = [{"type": "data", "data": {"call_id": call, "name": name, "arguments": s}}]
        self.emit({"object": "content", "type": "data", "delta": False, "msg_id": None, "data": done[0]["data"]})
        self.emit({"object": "message", "id": a, "type": "plugin_call", "role": "assistant", "status": "completed", "content": done})
        self.saved.append(msg("assistant", done, "plugin_call", self.turn))
        self.emit({"object": "message", "id": b, "type": "plugin_call_output", "role": "tool", "status": "in_progress", "content": []})
        out, state = work()
        res = [{"type": "data", "data": {"call_id": call, "name": name, "output": out, "state": state}}]
        self.emit({"object": "message", "id": b, "type": "plugin_call_output", "role": "tool", "status": "completed", "content": res})
        self.saved.append(msg("tool", res, "plugin_call_output", self.turn))

    def approval(self):
        rid, ev = str(uuid.uuid4()), threading.Event()
        sid = CHATS[self.cid]["session_id"]
        a = {"request_id": rid, "session_id": sid, "root_session_id": sid, "agent_id": "default", "tool_name": "execute_shell_command", "severity": "HIGH", "findings_summary": "命令会删除文件", "tool_params": {"command": "rm -rf ./tmp-demo"}, "created_at": time.time(), "timeout_seconds": 120, "exact_target": "rm -rf ./tmp-demo", "similar_target": "rm *", "is_generalized": True, "_ev": ev, "_ok": None}
        with LOCK:
            APPROVALS[rid] = a
        try:
            while not ev.wait(0.2):
                self.pause(0)
                if time.time() > a["created_at"] + 120:
                    break
        finally:
            with LOCK:
                APPROVALS.pop(rid, None)
        return ("已删除 tmp-demo", "success") if a["_ok"] else ("用户拒绝了该操作", "denied")

    def main(self):
        r = {"object": "response", "metadata": {"turn_id": self.turn}}
        end = {**r, "status": "completed"}
        try:
            self.emit({**r, "status": "created"})
            self.emit({**r, "status": "in_progress"})
            self.pause(0.5)
            if "失败" in self.text:
                end = {**r, "status": "failed", "error": {"code": "quota", "message": "模型额度不足（模拟）"}}
                return
            self.say("先想一想用户要什么，再决定怎么回答。", "reasoning")
            if "长任务" in self.text:
                self.say("开始执行长任务。")
                self.tool("execute_shell_command", {"command": "sleep 12"}, lambda: (self.pause(12), ("长任务输出\n" * 20, "success"))[1])
                self.say("长任务已完成。")
            elif "审批" in self.text:
                self.tool("execute_shell_command", {"command": "rm -rf ./tmp-demo"}, self.approval)
                self.say("审批流程结束。")
            elif "图片" in self.text:
                self.say("这是图片：\n\n![示例图](/data/media/示例 图.png)\n\n![示例图](</data/media/示例 图.png>)")
            elif "很长" in self.text:
                self.say("\n\n".join(f"第 {i} 段。" + "持续输出的内容。" * 8 for i in range(1, 120)))
            else:
                self.say(MD)
            self.emit({"type": "turn_usage", "usage": {"total_tokens": 900}, "context_usage": {"estimated_tokens": 32000, "max_input_length": 128000, "context_usage_ratio": 25}})
        except InterruptedError:
            end = {**r, "status": "cancelled"}
        finally:
            with LOCK:
                if self.cid not in CHATS:  # 已删除或重置
                    CHATS[self.cid], MSGS[self.cid] = {"meta": {}}, []
                    self.gone = True
                MSGS[self.cid] += self.saved
                CHATS[self.cid].update(status="idle", updated_at=now())
                if CHATS[self.cid]["meta"].pop("console_placeholder_name", None):
                    CHATS[self.cid]["name"] = "标题：" + self.text[:12]
                self.done = True
                if getattr(self, "gone", False):
                    CHATS.pop(self.cid), MSGS.pop(self.cid)
            self.emit(end)
            self.emit(None)


class H(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def log_message(self, *a):
        pass

    def reply(self, body, code=200, ctype="application/json"):
        data = body if isinstance(body, bytes) else json.dumps(body, ensure_ascii=False).encode()
        self.send_response(code)
        self.send_header("Content-Type", ctype)
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def err(self, code, detail):
        self.reply({"detail": detail}, code)

    def stream(self, run, replay):
        self.send_response(200)
        self.send_header("Content-Type", "text/event-stream")
        self.send_header("Connection", "close")
        self.end_headers()
        self.close_connection = True
        if run is None:
            return
        q = queue.Queue()
        with LOCK:
            past = list(run.log)
            if not run.done:
                run.subs.append(q)
        send = lambda e: (self.wfile.write(b"data: " + json.dumps(e, ensure_ascii=False).encode() + b"\n\n"), self.wfile.flush())
        try:
            for e in past:
                if e is None:
                    return
                send(e)
            if replay:
                send({"type": "replay_end"})
            while True:
                try:
                    e = q.get(timeout=A.cut)
                except queue.Empty:
                    STATS["cuts"] += 1
                    return
                if e is None:
                    return
                send(e)
        except OSError:
            pass
        finally:
            with LOCK:
                if q in run.subs:
                    run.subs.remove(q)

    def handle_any(self):
        u = urlparse(self.path)
        q = {k: v[0] for k, v in parse_qs(u.query).items()}
        n = int(self.headers.get("Content-Length") or 0)
        raw = self.rfile.read(n)
        m, p = self.command, u.path
        body = json.loads(raw) if raw and "json" in (self.headers.get("Content-Type") or "") else {}
        if p == "/mock/stats":
            return self.reply({**STATS, "rules": RULES, "config": CONFIG, "cron": CRON, "chats": [c["name"] + ":" + c["status"] for c in CHATS.values()]})
        if p == "/mock/reset":
            STATS["asr"] = "disabled"
            with LOCK:
                for r in RUNS.values():
                    r.stopped.set()
                RUNS.clear()
                CHATS.clear()
                CHATS.update(copy.deepcopy(SEED[0]))
                MSGS.clear()
                MSGS.update(copy.deepcopy(SEED[1]))
                SLOT.update(provider_id="mock", model="mock-large")
            return self.reply({})
        if p == "/mock/expire":
            globals()["TOKEN"] = "mock-" + uuid.uuid4().hex
            return self.reply({})
        if p == "/mock/asr":
            STATS["asr"] = q["mode"]
            return self.reply({})
        if p == "/api/version":
            return self.reply({"version": "2.3.1-mock"})
        if p == "/api/auth/status":
            return self.reply({"enabled": True, "has_users": True})
        if p == "/api/auth/login":
            if (body.get("username"), body.get("password")) != ("tester", "tester-pass"):
                return self.err(401, "Invalid username or password")
            return self.reply({"token": TOKEN, "username": "tester"})
        if p == "/v1/audio/transcriptions":  # 模拟硅基流动
            if self.headers.get("Authorization") != "Bearer mock-asr-key":
                return self.reply("Invalid token", 401)
            ok = b"RIFF" in raw and b"WAVE" in raw and b"FunAudioLLM/SenseVoiceSmall" in raw
            return self.reply({"text": "<|zh|>这是语音转写的文字。😊"}) if ok else self.reply({"code": 20012, "message": "bad file"}, 400)
        if self.headers.get("Authorization") != "Bearer " + TOKEN:
            return self.err(401, "Not authenticated")
        if p == "/api/auth/verify":
            return self.reply({"valid": True, "username": "tester"})
        if p == "/api/auth/revoke-token":
            return self.reply({"ok": True})
        if p == "/api/workspace/transcription-provider-type":
            return self.reply({"transcription_provider_type": "disabled" if STATS.get("asr", "disabled") == "disabled" else "whisper_api"})
        if p == "/api/workspace/transcribe":
            if STATS["asr"] == "broken":
                return self.err(500, "Transcription failed. Check provider configuration.")
            return self.reply({"text": "服务器转写的文字。"}) if b"RIFF" in raw and b'filename="voice.wav"' in raw else self.err(400, "bad file")
        if p == "/api/agents":
            base = {"workspace_dir": "/data", "enabled": True, "pinned": False, "startup_status": "running", "available_in_chat": True, "active_model": None}
            return self.reply({"agents": [{**base, "id": "default", "name": "默认助手", "description": "通用助手"}, {**base, "id": "coder", "name": "代码助手", "description": "写代码", "active_model": {"provider_id": "mock", "model": "mock-mini"}}, {**base, "id": "off", "name": "已停用", "description": "", "enabled": False}]})
        if p == "/api/models":
            return self.reply(MODELS) if q.get("view") == "selected" else self.err(400, "缺少 view=selected")
        if p == "/api/models/active":
            if m == "PUT":
                SLOT.update(provider_id=body["provider_id"], model=body["model"])
            return self.reply({"active_llm": SLOT})
        if p == "/api/token-usage":
            day = lambda i: {"prompt_tokens": 9000 + i * 700, "completion_tokens": 1200, "call_count": 5}
            return self.reply({"total_prompt_tokens": 223000, "total_completion_tokens": 18000, "total_calls": 75, "by_model": {"mock:mock-large": day(9), "mock:mock-mini": day(1)}, "by_date": {now(i)[:10]: day(i) for i in range(14)}})
        if p == "/api/console/push-messages":
            if "session_id" in q:
                return self.err(400, "不应带 session_id")
            with LOCK:
                return self.reply({"messages": [], "pending_approvals": [{k: v for k, v in a.items() if k[0] != "_"} for a in APPROVALS.values()]})
        if g := re.fullmatch(r"/api/approval/(approve|deny)", p):
            a = APPROVALS.get(body.get("request_id"))
            if not a:
                return self.err(404, "not found")
            if a["root_session_id"] != body.get("session_id"):
                return self.err(403, "Root session mismatch")
            if g[1] == "approve" and body.get("scope") != "once":
                RULES.append(body.get("scope") or "exact")
            a["_ok"] = g[1] == "approve"
            a["_ev"].set()
            return self.reply({"success": True, "message": "", "request_id": a["request_id"]})
        if p.startswith("/api/files/preview/"):
            path = "/" + unquote(unquote(p[len("/api/files/preview/"):]))
            return self.reply(FILES[path], 200, "application/octet-stream") if path in FILES else self.err(404, "Not found")
        g = re.fullmatch(r"/api/agents/([^/]+)(/.*)", p)
        return self.agent(m, g[2], q, body, raw, unquote(g[1])) if g else self.err(404, "no route " + p)

    def agent(self, m, p, q, body, raw, who):
        if p == "/console/chat":
            chat = next((c for c in CHATS.values() if c["session_id"] == body["session_id"]), None)
            run = RUNS.get(chat["id"]) if chat else None
            if body.get("reconnect"):
                STATS["reattach"] += 1
                return self.stream(run if run and not run.done else None, True)
            if run and not run.done:
                return self.err(409, "A task is already running for this chat.")
            STATS["user_turns"] += 1
            inp = body["input"][0]
            t = "".join(c.get("text", "") for c in inp["content"])
            with LOCK:
                run = RUNS[chat["id"]] = Run(chat["id"], t, None)
                MSGS[chat["id"]].append(msg("user", inp["content"], turn=run.turn, client=(inp.get("metadata") or {}).get("qwenpaw_client_message_id")))
                chat["status"] = "running"
            return self.stream(run, False)
        if p == "/console/chat/stop":
            run = RUNS.get(q["chat_id"])
            if run:
                run.stopped.set()
            return self.reply({"stopped": bool(run)})
        if p == "/console/upload":
            head, rest = raw.split(b"\r\n\r\n", 1)
            name = re.search(rb'filename="([^"]*)"', head)[1].decode()
            data = rest[:rest.rindex(b"\r\n--")]
            path = f"/data/media/{uuid.uuid4().hex}_{name}"
            FILES[path] = data
            return self.reply({"url": path, "file_name": name, "size": len(data)})
        if p == "/chats":
            if m == "POST":
                cid = add_chat(body["name"], agent=who)
                CHATS[cid].update(session_id=body["session_id"], meta=body.get("meta") or {})
                return self.reply(CHATS[cid])
            want = q.get("archived") == "true"
            return self.reply([c for c in CHATS.values() if bool(c["archived_at"]) == want and c["_agent"] == who])
        if p == "/chats/groups":
            return self.reply([{"id": "default", "name": "Default", "kind": "default"}, {"id": "work", "name": "工作", "kind": "custom"} if who == "default" else {"id": "code", "name": "代码", "kind": "custom"}])
        if p == "/chats/thinking-default":
            return self.reply(self.thinking({"runtime_context": {"model": {"provider_id": q["provider_id"], "model": q["model"]}}} if q else {}))
        if g := re.fullmatch(r"/chats/([^/]+)(/.*)?", p):
            c, sub = CHATS.get(g[1]), g[2]
            if not c:
                return self.err(404, "Chat not found")
            rc = c["meta"].setdefault("runtime_context", {})
            if sub is None and m == "PUT":
                c.update({k: v for k, v in body.items() if k in ("name", "pinned", "group_id")})
                return self.reply(c)
            if sub is None and m == "DELETE":
                CHATS.pop(g[1])
                return self.reply({"deleted": True})
            if sub == "/status":
                return self.reply({"status": c["status"]})
            if sub == "/messages":
                ms = MSGS[g[1]]
                stop = int(q["before"]) if "before" in q else len(ms)
                start = max(0, stop - 2 * int(q.get("limit", 5)))
                return self.reply({"messages": ms[start:stop], "has_more": start > 0, "next_before": str(start) if start else None})
            if sub in ("/archive", "/unarchive"):
                c["archived_at"] = now() if sub == "/archive" else None
                return self.reply(c)
            if sub == "/model":
                rc["model"] = body
                return self.reply(self.thinking(c["meta"]))
            if sub == "/thinking":
                if m == "PUT":
                    rc["level"] = body["level"]
                return self.reply(self.thinking(c["meta"]))
        if p == "/workspace/running-config":
            if m == "PUT":
                CONFIG.clear()
                CONFIG.update(body)
            return self.reply(CONFIG)
        for path, items in (("/skills", SKILLS), ("/tools", TOOLS), ("/mcp", MCP), ("/cron/jobs", CRON)):
            if p == path:
                return self.reply(items)
        if g := re.fullmatch(r"/skills/([^/]+)/(enable|disable)", p):
            next(s for s in SKILLS if s["name"] == unquote(g[1]))["enabled"] = g[2] == "enable"
            return self.reply({"ok": True})
        if g := re.fullmatch(r"/tools/([^/]+)/toggle|/mcp/toggle/([^/]+)", p):
            if g[1] == "browser":
                return self.err(500, "模拟失败")
            it = next(t for t in TOOLS if t["name"] == g[1]) if g[1] else MCP[0]
            it["enabled"] = not it["enabled"]
            return self.reply(it)
        if m == "PUT" and p == "/cron/jobs/job1":
            if len((body["schedule"].get("cron") or "").split()) != 5 and body["schedule"]["type"] == "cron":
                return self.err(422, "cron must have 5 fields")
            CRON[0] = body
            return self.reply(body)
        if g := re.fullmatch(r"/cron/jobs/([^/]+)/(pause|resume|run)", p):
            if g[2] != "run":
                CRON[0]["enabled"] = g[2] == "resume"
            return self.reply({"ok": True})
        self.err(404, "no route " + p)

    @staticmethod
    def thinking(meta):
        rc = meta.get("runtime_context") or {}
        s = rc.get("model") or SLOT
        mini = s["model"] == "mock-mini"
        return {**s, "model_name": s["model"], "model_source": "session" if rc.get("model") else "global", "control": {"kind": "effort", "efforts": ["low", "high"] if mini else ["low", "medium", "high", "max"], "supports_off": not mini}, "value": {"level": rc.get("level", "inherit")}, "effective": {"level": rc.get("level", "medium")}}

    do_GET = do_POST = do_PUT = do_PATCH = do_DELETE = handle_any


class S(ThreadingHTTPServer):
    daemon_threads = True
    request_queue_size = 64


print(f"mock on http://127.0.0.1:{A.port} cut={A.cut}s", flush=True)
S(("127.0.0.1", A.port), H).serve_forever()
