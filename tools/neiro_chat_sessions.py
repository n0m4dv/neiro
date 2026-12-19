#!/usr/bin/env python3
import json
import os
import sys
import time
import uuid

SESS_DIR = os.environ.get("NEIRO_CHAT_SESSIONS_DIR", "kokan/chat_sessions")


def ensure_dir():
    os.makedirs(SESS_DIR, exist_ok=True)


def sess_path(sid):
    # sanitize id: allow alnum, _, -
    safe = "".join(c for c in sid if c.isalnum() or c in ("_", "-"))
    if not safe:
        raise ValueError("invalid session id")
    return os.path.join(SESS_DIR, safe + ".json")


def read_json(path):
    with open(path, "r", encoding="utf-8", errors="ignore") as f:
        raw = f.read()
    raw = raw.replace("\\n", "\n") if raw.count("\n") == 0 and "\\n" in raw else raw
    return json.loads(raw)


def write_json(path, obj):
    tmp = path + ".tmp"
    with open(tmp, "w", encoding="utf-8") as f:
        json.dump(obj, f, ensure_ascii=False, indent=2)
    os.replace(tmp, path)


def cmd_list():
    ensure_dir()
    items = []
    for name in os.listdir(SESS_DIR):
        if not name.endswith(".json"):
            continue
        path = os.path.join(SESS_DIR, name)
        try:
            s = read_json(path)
            msgs = s.get("messages") or []
            items.append({
                "id": s.get("id") or name[:-5],
                "title": s.get("title") or "",
                "created_at": s.get("created_at") or "",
                "updated_at": s.get("updated_at") or "",
                "model": s.get("model") or "",
                "model_dir": s.get("model_dir") or "",
                "message_count": len(msgs),
            })
        except Exception:
            continue
    items.sort(key=lambda x: x.get("updated_at") or x.get("created_at") or "", reverse=True)
    print(json.dumps({"sessions": items}, ensure_ascii=False))


def cmd_get(sid):
    path = sess_path(sid)
    if not os.path.isfile(path):
        print(json.dumps({"error": "not found"}, ensure_ascii=False))
        return 2
    try:
        s = read_json(path)
        print(json.dumps(s, ensure_ascii=False))
        return 0
    except Exception as e:
        print(json.dumps({"error": "read failed: " + str(e)}, ensure_ascii=False))
        return 2


def cmd_create(title="", model="", model_dir=""):
    ensure_dir()
    sid = "sess_" + time.strftime("%Y%m%d_%H%M%S") + "_" + uuid.uuid4().hex[:8]
    now = time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime())
    if not title:
        title = "Новый чат"
    sess = {
        "id": sid,
        "title": title,
        "created_at": now,
        "updated_at": now,
        "model": model,
        "model_dir": model_dir,
        "messages": [],
    }
    write_json(sess_path(sid), sess)
    print(json.dumps(sess, ensure_ascii=False))


def cmd_save(sid, data_file):
    path = sess_path(sid)
    with open(data_file, "r", encoding="utf-8", errors="ignore") as f:
        raw = f.read()
    obj = json.loads(raw)
    obj["id"] = os.path.basename(path)[:-5]
    if not obj.get("updated_at"):
        obj["updated_at"] = time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime())
    ensure_dir()
    write_json(path, obj)
    print(json.dumps({"ok": True, "id": obj["id"]}, ensure_ascii=False))


def cmd_delete(sid):
    path = sess_path(sid)
    if os.path.isfile(path):
        os.remove(path)
    print(json.dumps({"ok": True, "id": sid}, ensure_ascii=False))


def main():
    if len(sys.argv) < 2:
        print(json.dumps({"error": "usage: list|get|create|save|delete"}))
        return 1
    cmd = sys.argv[1]
    if cmd == "list":
        cmd_list()
        return 0
    if cmd == "get":
        if len(sys.argv) < 3:
            print(json.dumps({"error": "missing id"})); return 1
        return cmd_get(sys.argv[2]) or 0
    if cmd == "create":
        title = sys.argv[2] if len(sys.argv) > 2 else ""
        model = sys.argv[3] if len(sys.argv) > 3 else ""
        mdir = sys.argv[4] if len(sys.argv) > 4 else ""
        cmd_create(title, model, mdir)
        return 0
    if cmd == "save":
        if len(sys.argv) < 4:
            print(json.dumps({"error": "missing id or data_file"})); return 1
        cmd_save(sys.argv[2], sys.argv[3])
        return 0
    if cmd == "delete":
        if len(sys.argv) < 3:
            print(json.dumps({"error": "missing id"})); return 1
        cmd_delete(sys.argv[2])
        return 0
    print(json.dumps({"error": "unknown command"}))
    return 1


if __name__ == "__main__":
    sys.exit(main())
