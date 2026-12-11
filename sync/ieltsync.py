#!/usr/bin/env python3
"""IELTS Studio 题库同步引擎。

把在线题库同步到本地 SQLite（~/Library/Application Support/IELTSStudio/bank.db），
供 IELTS Studio 应用读取。只用标准库，兼容 /usr/bin/python3 (3.9)。

子命令：
  daily              每日任务：目录、专辑、热榜、新题内容、轮换复核、写作、答案（每日限额）
  sync               手动立即同步，内容同 daily，但不受下午跳过规则影响
  catalog            只同步目录、专辑、热榜
  content [--limit]  拉取缺失的单元内容（再加轮换复核）
  writing [--limit]  拉取写作单元详情
  answers [--limit]  交空白答卷取标准答案（受每日限额约束）
  recheck UNIT_ID…   对一个或多个单元重交一次，核对答案
  status             输出 JSON 状态，供应用读取

登录凭证按顺序取：IELTS Studio 里登录后存在钥匙串的凭证（服务名 local.ieltsstudio.9fnnn），
数据文件夹 auth/token，最后是本机桌面客户端的登录状态。目录和题目内容不需要登录。
"""
import argparse
import datetime as dt
import fcntl
import glob
import hashlib
import json
import os
import random
import re
import sqlite3
import struct
import subprocess
import sys
import time
import traceback
import urllib.error
import urllib.request
from urllib.parse import urlencode

API = "https://www.9fnnn.com/api"
UA = "IELTSStudio-sync/1.0"
DATA = os.path.expanduser("~/Library/Application Support/IELTSStudio")
BANK_DB = os.path.join(DATA, "bank.db")
LOG_DIR = os.path.join(DATA, "logs")
OWN_TOKEN_FILE = os.path.join(DATA, "auth", "token")
OFFICIAL_LS = os.path.expanduser(
    "~/Library/Application Support/xxgg-electron/Local Storage/leveldb")
KEYCHAIN_SERVICE = "local.ieltsstudio.9fnnn"
SECURITY = "/usr/bin/security"
RENEW_EVERY = 12 * 3600      # App 登录的凭证每 12 小时续期一次

READ_INTERVAL = 2.5          # 普通读取请求之间的最小间隔（秒）
SUBMIT_INTERVAL = (5.0, 10.0)  # 交卷请求之间的随机间隔（秒）
ANSWERS_PER_DAY = 100        # 每天最多交卷取答案的单元数
ROLLING_PER_DAY = 25         # 每天轮换复核的单元数
ENTRY_MODES = "memory_link"

VOLATILE_KEYS = {
    "userAnswer", "state", "bookmarked", "lastAttemptAt", "myAccuracy",
    "progressStatus", "resultId", "averageAccuracy", "sevenDayReportTotal",
    "actionState", "hasDraft", "hasSubmitted", "lastSavedAt", "latestAttemptId",
    "latestAttemptStatus", "primaryActionLabel", "primaryActionType",
    "reviewAttemptId", "reviewAttemptStatus", "reviewAvailable", "submittedAt",
    "completedUnitCount", "progressPercent", "lastStudiedAt",
}


# ---------------------------------------------------------------- utilities

def now():
    return dt.datetime.now().replace(microsecond=0).isoformat(sep=" ")


def today():
    return dt.date.today().isoformat()


_log_fp = None


def log(msg):
    global _log_fp
    line = "[%s] %s" % (now(), msg)
    print(line, file=sys.stderr, flush=True)
    try:
        if _log_fp is None:
            os.makedirs(LOG_DIR, exist_ok=True)
            _log_fp = open(os.path.join(LOG_DIR, "sync.log"), "a", encoding="utf-8")
        _log_fp.write(line + "\n")
        _log_fp.flush()
    except OSError:
        pass


def normalize(x):
    if isinstance(x, dict):
        return {k: normalize(v) for k, v in x.items() if k not in VOLATILE_KEYS}
    if isinstance(x, list):
        return [normalize(v) for v in x]
    return x


def content_hash(x):
    blob = json.dumps(normalize(x), sort_keys=True, ensure_ascii=False, separators=(",", ":"))
    return hashlib.sha256(blob.encode("utf-8")).hexdigest()


def dumps(x):
    return json.dumps(x, ensure_ascii=False, separators=(",", ":"))


def as_list(data):
    if isinstance(data, list):
        return data
    if isinstance(data, dict):
        for k in ("list", "items", "records", "albums"):
            if isinstance(data.get(k), list):
                return data[k]
    return []


# ------------------------------------------------- token from the official app
# 题库的桌面客户端把登录 token 存在 Chromium localStorage（LevelDB）里。
# 这里实现一个最小的只读 LevelDB 解析器（日志文件 + SSTable + snappy）。

def _varint(b, i):
    r = s = 0
    while True:
        c = b[i]
        i += 1
        r |= (c & 0x7F) << s
        s += 7
        if c < 0x80:
            return r, i


def _snappy(src):
    _, i = _varint(src, 0)
    out = bytearray()
    n = len(src)
    while i < n:
        tag = src[i]
        i += 1
        t = tag & 3
        if t == 0:
            ln = tag >> 2
            if ln >= 60:
                nb = ln - 59
                ln = int.from_bytes(src[i:i + nb], "little")
                i += nb
            ln += 1
            out += src[i:i + ln]
            i += ln
            continue
        if t == 1:
            ln = ((tag >> 2) & 7) + 4
            off = ((tag >> 5) << 8) | src[i]
            i += 1
        elif t == 2:
            ln = (tag >> 2) + 1
            off = int.from_bytes(src[i:i + 2], "little")
            i += 2
        else:
            ln = (tag >> 2) + 1
            off = int.from_bytes(src[i:i + 4], "little")
            i += 4
        start = len(out) - off
        for k in range(ln):
            out.append(out[start + k])
    return bytes(out)


def _log_entries(data):
    block = 32768
    i, buf = 0, b""
    while i + 7 <= len(data):
        left = block - (i % block)
        if left < 7:
            i += left
            continue
        length = struct.unpack("<H", data[i + 4:i + 6])[0]
        typ = data[i + 6]
        payload = data[i + 7:i + 7 + length]
        i += 7 + length
        if typ == 0:
            i = (i // block + 1) * block
            continue
        if typ == 1:
            rec = payload
        elif typ == 2:
            buf = payload
            continue
        elif typ == 3:
            buf += payload
            continue
        else:
            rec, buf = buf + payload, b""
        seq = struct.unpack("<Q", rec[:8])[0]
        count = struct.unpack("<I", rec[8:12])[0]
        j = 12
        for n in range(count):
            tag = rec[j]
            j += 1
            kl, j = _varint(rec, j)
            key = rec[j:j + kl]
            j += kl
            val = None
            if tag == 1:
                vl, j = _varint(rec, j)
                val = rec[j:j + vl]
                j += vl
            yield seq + n, key, val


def _block(data, off, size):
    raw = data[off:off + size]
    return _snappy(raw) if data[off + size] == 1 else raw


def _block_entries(block):
    nrest = struct.unpack("<I", block[-4:])[0]
    end = len(block) - 4 - 4 * nrest
    i, last = 0, b""
    while i < end:
        shared, i = _varint(block, i)
        nonshared, i = _varint(block, i)
        vl, i = _varint(block, i)
        key = last[:shared] + block[i:i + nonshared]
        i += nonshared
        val = block[i:i + vl]
        i += vl
        last = key
        yield key, val


def _sst_entries(data):
    footer = data[-48:]
    _, i = _varint(footer, 0)
    _, i = _varint(footer, i)
    io, i = _varint(footer, i)
    isz, i = _varint(footer, i)
    for _, handle in _block_entries(_block(data, io, isz)):
        bo, j = _varint(handle, 0)
        bs, j = _varint(handle, j)
        for ikey, val in _block_entries(_block(data, bo, bs)):
            tagnum = struct.unpack("<Q", ikey[-8:])[0]
            yield tagnum >> 8, ikey[:-8], (val if (tagnum & 0xFF) == 1 else None)


def official_app_token():
    best_seq, best_val = -1, None
    for path in glob.glob(os.path.join(OFFICIAL_LS, "*.ldb")) + glob.glob(os.path.join(OFFICIAL_LS, "*.log")):
        try:
            with open(path, "rb") as f:
                data = f.read()
            entries = _sst_entries(data) if path.endswith(".ldb") else _log_entries(data)
            for seq, key, val in entries:
                if key.endswith(b"\x00\x01token") and seq > best_seq:
                    best_seq, best_val = seq, val
        except Exception:
            continue
    if not best_val:
        return None
    if best_val[:1] == b"\x01":
        return best_val[1:].decode("latin1") or None
    if best_val[:1] == b"\x00":
        return best_val[1:].decode("utf-16-le") or None
    return None


# ---------------------------------------------------- token from the keychain
# App 用 /usr/bin/security 写入，这里也只用它读写，钥匙串不会弹授权框；凭证经标准输入传递，不进进程参数。

def _security(args, stdin=None):
    try:
        r = subprocess.run([SECURITY] + args, input=stdin, capture_output=True, text=True, timeout=20)
        return r.returncode, r.stdout
    except Exception:
        return -1, ""


def keychain_token():
    code, out = _security(["find-generic-password", "-s", KEYCHAIN_SERVICE, "-w"])
    tok = out.strip()
    return tok if code == 0 and tok else None


def keychain_account():
    code, out = _security(["find-generic-password", "-s", KEYCHAIN_SERVICE])
    m = re.search(r'"acct"<blob>="(.*)"', out) if code == 0 else None
    return m.group(1) if m else None


def keychain_save(account, token):
    if not account or not token or any(c in account + token for c in '"\\\n\r'):
        return False
    cmd = 'add-generic-password -U -s %s -a "%s" -l "IELTS Studio 题库登录" -w "%s"\n' % (
        KEYCHAIN_SERVICE, account, token)
    _security(["-i"], stdin=cmd)
    return keychain_token() == token


def load_token():
    tok = keychain_token()
    if tok:
        return tok, "keychain"
    if os.path.exists(OWN_TOKEN_FILE):
        with open(OWN_TOKEN_FILE, encoding="utf-8") as f:
            tok = f.read().strip()
        if tok:
            return tok, "app"
    tok = official_app_token()
    return (tok, "official") if tok else (None, None)


# ------------------------------------------------------------------- client

class AuthError(Exception):
    pass


class ApiError(Exception):
    pass


class EntitlementError(ApiError):
    """账号没有开通某项功能（业务码 401 + XXX_ENTITLEMENT_REQUIRED），不是登录失效"""


ENTITLEMENT_NAMES = {
    "MIXED_PRACTICE_ENTITLEMENT_REQUIRED": "组卷练习",
    "HIGH_FREQUENCY_MORE_ROWS_ENTITLEMENT_REQUIRED": "高频榜完整列表",
}
MISSING_ENTITLEMENTS = set()


class Client:
    def __init__(self, token=None):
        self.token = token
        self.last = 0.0
        self.requests = 0

    def call(self, method, path, params=None, body=None, auth=False, interval=READ_INTERVAL, timeout=30):
        url = API + path
        if params:
            q = {k: v for k, v in params.items() if v is not None and v != ""}
            if q:
                url += "?" + urlencode(q)
        headers = {"User-Agent": UA, "Accept": "application/json"}
        data = None
        if body is not None:
            data = json.dumps(body).encode("utf-8")
            headers["Content-Type"] = "application/json"
        if auth:
            if not self.token:
                raise AuthError("没有可用的登录 token")
            headers["token"] = self.token
        delay = 8
        for attempt in range(4):
            wait = interval - (time.time() - self.last)
            if wait > 0:
                time.sleep(wait)
            self.last = time.time()
            self.requests += 1
            try:
                req = urllib.request.Request(url, data=data, method=method, headers=headers)
                with urllib.request.urlopen(req, timeout=timeout) as r:
                    payload = json.loads(r.read().decode("utf-8"))
            except urllib.error.HTTPError as e:
                if e.code in (401, 403):
                    raise AuthError("HTTP %d %s" % (e.code, path))
                if (e.code == 429 or e.code >= 500) and attempt < 3:
                    log("HTTP %d %s，%d 秒后重试" % (e.code, path, delay))
                    time.sleep(delay)
                    delay *= 3
                    continue
                raise ApiError("HTTP %d %s" % (e.code, path))
            except (urllib.error.URLError, TimeoutError, ConnectionError, OSError) as e:
                if attempt < 3:
                    log("网络错误 %s %s，%d 秒后重试" % (e, path, delay))
                    time.sleep(delay)
                    delay *= 3
                    continue
                raise ApiError("网络错误 %s %s" % (e, path))
            except ValueError:
                raise ApiError("非 JSON 响应 %s" % path)
            code = str(payload.get("code"))
            if code == "200":
                return payload.get("data")
            msg = str(payload.get("msg") or payload.get("message") or "")
            data_ = payload.get("data") if isinstance(payload.get("data"), dict) else {}
            detail = " ".join(str(data_.get(k) or "") for k in ("error", "businessCode"))
            ent = re.search(r"[A-Z_]+_ENTITLEMENT_REQUIRED", msg + " " + detail)
            if ent and "PRACTICE_AUTH_REQUIRED" not in msg + detail:
                name = ent.group(0)
                if name not in MISSING_ENTITLEMENTS:
                    MISSING_ENTITLEMENTS.add(name)
                    log("当前账号没有「%s」权限（%s），这部分内容跳过" % (ENTITLEMENT_NAMES.get(name, name), name))
                raise EntitlementError("权限不足 %s %s" % (name, path))
            # 服务器对已下线的题也返回业务码 401（msg 为 "... not found"），这是单篇失败，不是登录失效
            if "not found" not in msg.lower() and (
                    code in ("401", "403", "10401", "10403") or "PRACTICE_AUTH_REQUIRED" in detail
                    or "login" in msg.lower() or "登录" in msg or "AUTH" in msg):
                raise AuthError("业务码 %s %s %s" % (code, msg, path))
            raise ApiError("业务码 %s %s %s" % (code, msg, path))
        raise ApiError("重试次数用尽 %s" % path)


# ----------------------------------------------------------------- database

SCHEMA = """
PRAGMA journal_mode=WAL;
CREATE TABLE IF NOT EXISTS meta(key TEXT PRIMARY KEY, value TEXT);
CREATE TABLE IF NOT EXISTS units(
  unit_id TEXT PRIMARY KEY, channel TEXT, title TEXT, title_zh TEXT,
  part_id TEXT, part_code TEXT, part_no TEXT, task_type TEXT,
  first_seen TEXT, last_seen TEXT, removed INTEGER DEFAULT 0);
CREATE TABLE IF NOT EXISTS albums(
  album_id TEXT PRIMARY KEY, kind TEXT, channel TEXT, title TEXT, unit_count INTEGER,
  display_order INTEGER, raw TEXT, members_hash TEXT, updated_at TEXT, active INTEGER DEFAULT 1);
CREATE TABLE IF NOT EXISTS album_units(
  album_id TEXT, unit_id TEXT, position INTEGER, info TEXT,
  PRIMARY KEY(album_id, unit_id));
CREATE TABLE IF NOT EXISTS unit_content(
  unit_id TEXT PRIMARY KEY, version INTEGER, content_hash TEXT, json TEXT,
  fetched_at TEXT, verified_at TEXT);
CREATE TABLE IF NOT EXISTS unit_content_history(
  unit_id TEXT, version INTEGER, content_hash TEXT, json TEXT, fetched_at TEXT,
  PRIMARY KEY(unit_id, version));
CREATE TABLE IF NOT EXISTS answers(
  unit_id TEXT PRIMARY KEY, attempt_id TEXT, content_hash TEXT,
  submit_json TEXT, review_json TEXT, fetched_at TEXT);
CREATE TABLE IF NOT EXISTS answer_keys(
  question_id TEXT, unit_id TEXT, part_id TEXT, q_number TEXT, right_answer TEXT, fetched_at TEXT,
  PRIMARY KEY(unit_id, q_number));
CREATE TABLE IF NOT EXISTS hot_lists(
  album_id TEXT PRIMARY KEY, channel TEXT, title TEXT, raw TEXT, fetched_at TEXT);
CREATE TABLE IF NOT EXISTS sync_runs(
  id INTEGER PRIMARY KEY AUTOINCREMENT, started_at TEXT, finished_at TEXT, mode TEXT,
  status TEXT, summary TEXT, error TEXT);
CREATE TABLE IF NOT EXISTS events(
  id INTEGER PRIMARY KEY AUTOINCREMENT, at TEXT, day TEXT, kind TEXT, unit_id TEXT, detail TEXT);
CREATE INDEX IF NOT EXISTS events_day_kind ON events(day, kind);
"""


def open_db():
    os.makedirs(DATA, exist_ok=True)
    db = sqlite3.connect(BANK_DB, timeout=30)
    db.row_factory = sqlite3.Row
    db.executescript(SCHEMA)
    cols = {r[1] for r in db.execute("PRAGMA table_info(units)")}
    for col in ("entry_mode", "entry_label", "entry_url"):
        if col not in cols:
            db.execute("ALTER TABLE units ADD COLUMN %s TEXT" % col)
            # 新增列后强制完整拉一次目录，回填每个单元的入口类型
            db.execute("DELETE FROM meta WHERE key='directory_hash'")
    db.commit()
    return db


MEMORY_LINK = "memory_link"


def entry_of(*objs):
    """回忆梗概单元（entryMode=memory_link）没有题目内容，只有一个外部链接。"""
    for o in objs:
        if isinstance(o, dict) and o.get("entryMode"):
            return o.get("entryMode"), o.get("entryLabel"), o.get("entryUrl")
    return None


def meta_get(db, key, default=None):
    row = db.execute("SELECT value FROM meta WHERE key=?", (key,)).fetchone()
    return row[0] if row else default


def meta_set(db, key, value):
    db.execute("INSERT INTO meta(key,value) VALUES(?,?) ON CONFLICT(key) DO UPDATE SET value=excluded.value",
               (key, value))


def event(db, kind, unit_id=None, detail=None):
    db.execute("INSERT INTO events(at,day,kind,unit_id,detail) VALUES(?,?,?,?,?)",
               (now(), today(), kind, unit_id, detail))


def upsert_unit(db, unit_id, channel, title=None, title_zh=None, part_id=None, part_code=None,
                part_no=None, task_type=None, entry=None):
    ts = now()
    if entry:
        db.execute("UPDATE units SET entry_mode=?, entry_label=?, entry_url=? WHERE unit_id=?",
                   (entry[0], entry[1], entry[2], unit_id))
    cur = db.execute("SELECT unit_id FROM units WHERE unit_id=?", (unit_id,)).fetchone()
    if cur is None:
        db.execute(
            "INSERT INTO units(unit_id,channel,title,title_zh,part_id,part_code,part_no,task_type,first_seen,last_seen)"
            " VALUES(?,?,?,?,?,?,?,?,?,?)",
            (unit_id, channel, title, title_zh, part_id, part_code, part_no, task_type, ts, ts))
        if entry:
            db.execute("UPDATE units SET entry_mode=?, entry_label=?, entry_url=? WHERE unit_id=?",
                       (entry[0], entry[1], entry[2], unit_id))
        event(db, "new_unit", unit_id, "%s %s" % (channel, title or ""))
        return True
    db.execute(
        "UPDATE units SET channel=COALESCE(?,channel), title=COALESCE(?,title), title_zh=COALESCE(?,title_zh),"
        " part_id=COALESCE(?,part_id), part_code=COALESCE(?,part_code), part_no=COALESCE(?,part_no),"
        " task_type=COALESCE(?,task_type), last_seen=?, removed=0 WHERE unit_id=?",
        (channel, title, title_zh, part_id, part_code, part_no, task_type, ts, unit_id))
    return False


# ------------------------------------------------------------------ catalog

def sync_catalog(db, client, stats):
    # 1. 题库目录（带上次的哈希，没变化时只返回很小的响应）
    known = meta_get(db, "directory_hash")
    d = client.call("GET", "/practice/v1/unit-title-directory", {"knownHash": known})
    if d and d.get("unchanged") is True and d.get("directoryHash") == known:
        stats["directory"] = "unchanged"
    else:
        if d and d.get("unchanged") is True:
            d = client.call("GET", "/practice/v1/unit-title-directory")
        items = d.get("items") or []
        seen = set()
        new = 0
        for it in items:
            part = (it.get("parts") or [{}])[0]
            seen.add(it["unitId"])
            entry = entry_of(part, it) or (None, None, None)
            new += upsert_unit(db, it["unitId"], it.get("channel"), it.get("title"), it.get("titleZh"),
                               part.get("partId"), part.get("partCode"), part.get("partNo"), entry=entry)
        for row in db.execute("SELECT unit_id FROM units WHERE channel IN ('listening','reading') AND removed=0"):
            if row[0] not in seen:
                db.execute("UPDATE units SET removed=1 WHERE unit_id=?", (row[0],))
                event(db, "unit_removed", row[0])
        meta_set(db, "directory_hash", d.get("directoryHash"))
        stats["directory"] = "changed: %d units, %d new" % (len(items), new)
    db.commit()

    # 2. 听力/阅读专辑及成员
    active = set()
    for kind, list_path, units_path in (
        ("album", "/practice/v1/albums", "/practice/v1/albums/%s/units"),
        ("writing", "/practice/v1/units/writing/albums", "/practice/v1/units/writing/albums/%s/units"),
    ):
        params = {"includeEntryModes": ENTRY_MODES} if kind == "album" else None
        albums = as_list(client.call("GET", list_path, params))
        for order, a in enumerate(albums):
            aid = str(a.get("id") or a.get("albumId"))
            active.add(aid)
            prev = db.execute("SELECT title, members_hash FROM albums WHERE album_id=?", (aid,)).fetchone()
            members_data = client.call("GET", units_path % aid, params)
            members = as_list(members_data)
            mhash = hashlib.sha256(",".join(str(m.get("unitId") or m.get("id")) for m in members).encode()).hexdigest()
            db.execute(
                "INSERT INTO albums(album_id,kind,channel,title,unit_count,display_order,raw,members_hash,updated_at,active)"
                " VALUES(?,?,?,?,?,?,?,?,?,1) ON CONFLICT(album_id) DO UPDATE SET kind=excluded.kind,"
                " channel=excluded.channel, title=excluded.title, unit_count=excluded.unit_count,"
                " display_order=excluded.display_order, raw=excluded.raw, members_hash=excluded.members_hash,"
                " updated_at=excluded.updated_at, active=1",
                (aid, kind, a.get("channel") or ("writing" if kind == "writing" else None), a.get("title"),
                 a.get("unitCount") or len(members), order,
                 dumps({k: v for k, v in (members_data or {}).items() if k != "list"}
                       if isinstance(members_data, dict) else {}),
                 mhash, now()))
            if prev is None or prev["title"] != a.get("title") or prev["members_hash"] != mhash:
                event(db, "album_changed", None, "%s → %s (%d)" % (prev["title"] if prev else "新专辑",
                                                                   a.get("title"), len(members)))
            db.execute("DELETE FROM album_units WHERE album_id=?", (aid,))
            for pos, m in enumerate(members):
                uid = str(m.get("unitId") or m.get("id"))
                part = (m.get("parts") or [{}])[0] if isinstance(m.get("parts"), list) else {}
                upsert_unit(db, uid, m.get("channel") or ("writing" if kind == "writing" else None),
                            m.get("title"), m.get("titleZh"),
                            m.get("partId") or part.get("partId") or part.get("id"),
                            m.get("partCode") or part.get("partCode"),
                            m.get("partNo") or part.get("partNo"), m.get("cardVariant"),
                            entry=entry_of(part, m))
                info = {k: m.get(k) for k in ("sevenDayReportTotal", "mixedSlot", "partNo", "cardVariant",
                                              "cardBodyText", "materialThumbnail", "sectionTabKeys",
                                              "topicTagColor", "supportsIntensive") if m.get(k) is not None}
                db.execute("INSERT OR REPLACE INTO album_units(album_id,unit_id,position,info) VALUES(?,?,?,?)",
                           (aid, uid, pos, dumps(info)))
            db.commit()
    for row in db.execute("SELECT album_id FROM albums WHERE active=1"):
        if row[0] not in active:
            db.execute("UPDATE albums SET active=0 WHERE album_id=?", (row[0],))
    stats["albums"] = len(active)

    # 3. 7 天热榜
    hot = as_list(client.call("GET", "/practice/v1/high-frequency/albums", {"includeEntryModes": ENTRY_MODES}))
    for a in hot:
        db.execute("INSERT OR REPLACE INTO hot_lists(album_id,channel,title,raw,fetched_at) VALUES(?,?,?,?,?)",
                   (str(a.get("albumId")), a.get("channel"), a.get("title"), dumps(a), now()))
    stats["hot_lists"] = len(hot)

    # 4. 搜索索引清单：packageHash 变了说明有题目内容被修改
    m = client.call("GET", "/practice/v1/part-keyword-search/manifest") or {}
    ph = m.get("packageHash")
    if ph and meta_get(db, "keyword_package_hash") not in (None, ph):
        event(db, "keyword_index_changed", None, ph)
        meta_set(db, "boost_rolling_day", today())
    if ph:
        meta_set(db, "keyword_package_hash", ph)
    db.commit()


# ------------------------------------------------------------------ content

def prio_join(col="u.unit_id"):
    """按当前专辑顺序排优先级：专辑靠前、专辑内靠前的单元先处理。"""
    return (" LEFT JOIN (SELECT au.unit_id, MIN(a.display_order * 100000 + au.position) AS prio"
            " FROM album_units au JOIN albums a ON a.album_id = au.album_id AND a.active = 1"
            " GROUP BY au.unit_id) p ON p.unit_id = %s " % col)


def store_content(db, unit_id, data):
    h = content_hash(data)
    ts = now()
    row = db.execute("SELECT version, content_hash FROM unit_content WHERE unit_id=?", (unit_id,)).fetchone()
    if row and row["content_hash"] == h:
        db.execute("UPDATE unit_content SET verified_at=? WHERE unit_id=?", (ts, unit_id))
        return "same"
    version = (row["version"] + 1) if row else 1
    blob = dumps(data)
    db.execute("INSERT OR REPLACE INTO unit_content(unit_id,version,content_hash,json,fetched_at,verified_at)"
               " VALUES(?,?,?,?,?,?)", (unit_id, version, h, blob, ts, ts))
    db.execute("INSERT OR REPLACE INTO unit_content_history(unit_id,version,content_hash,json,fetched_at)"
               " VALUES(?,?,?,?,?)", (unit_id, version, h, blob, ts))
    if row:
        event(db, "content_changed", unit_id, "v%d → v%d" % (row["version"], version))
        return "changed"
    return "new"


def sync_content(db, client, stats, limit=None, rolling=ROLLING_PER_DAY):
    missing = [r[0] for r in db.execute(
        "SELECT u.unit_id FROM units u" + prio_join() +
        " WHERE u.channel IN ('listening','reading') AND u.removed=0"
        " AND COALESCE(u.entry_mode,'') != 'memory_link'"
        " AND u.unit_id NOT IN (SELECT unit_id FROM unit_content)"
        " ORDER BY p.prio IS NULL, p.prio, u.unit_id")]
    if limit is not None:
        missing = missing[:limit]
    if meta_get(db, "boost_rolling_day") == today():
        rolling *= 2
    done_today = db.execute("SELECT COUNT(*) FROM events WHERE day=? AND kind='rolling_verified'",
                            (today(),)).fetchone()[0]
    rolling = max(0, rolling - done_today)
    verify = [r[0] for r in db.execute(
        "SELECT c.unit_id FROM unit_content c JOIN units u ON u.unit_id=c.unit_id" + prio_join("c.unit_id") +
        " WHERE u.removed=0 AND u.channel IN ('listening','reading') AND c.verified_at < ?"
        " ORDER BY p.prio IS NULL, c.verified_at LIMIT ?", (today(), rolling))] if rolling else []
    counts = {"new": 0, "same": 0, "changed": 0, "failed": 0}
    total = len(missing) + len(verify)
    for i, uid in enumerate(missing + verify):
        try:
            data = client.call("GET", "/practice/v1/units/%s/exam" % uid)
            res = store_content(db, uid, data)
            counts[res] += 1
            if uid in verify:
                event(db, "rolling_verified", uid, res)
            db.commit()
        except AuthError:
            raise
        except ApiError as e:
            if "PRACTICE_MEMORY_LINK_ONLY" in str(e):
                db.execute("UPDATE units SET entry_mode=? WHERE unit_id=?", (MEMORY_LINK, uid))
                db.commit()
                counts["memory_link"] = counts.get("memory_link", 0) + 1
                continue
            counts["failed"] += 1
            log("内容拉取失败 %s: %s" % (uid, e))
        if (i + 1) % 25 == 0:
            log("内容进度 %d/%d %s" % (i + 1, total, counts))
    stats["content"] = counts


def sync_writing(db, client, stats, limit=None):
    missing = [r[0] for r in db.execute(
        "SELECT u.unit_id FROM units u" + prio_join() +
        " WHERE u.channel='writing' AND u.removed=0 AND u.unit_id NOT IN (SELECT unit_id FROM unit_content)"
        " ORDER BY p.prio IS NULL, p.prio")]
    if limit is not None:
        missing = missing[:limit]
    counts = {"new": 0, "same": 0, "changed": 0, "failed": 0}
    for i, uid in enumerate(missing):
        try:
            data = client.call("GET", "/practice/v1/units/writing/%s" % uid, auth=True)
            counts[store_content(db, uid, data)] += 1
            db.commit()
        except AuthError:
            raise
        except EntitlementError:
            counts["failed"] += 1
            break
        except ApiError as e:
            counts["failed"] += 1
            log("写作拉取失败 %s: %s" % (uid, e))
        if (i + 1) % 25 == 0:
            log("写作进度 %d/%d %s" % (i + 1, len(missing), counts))
    stats["writing"] = counts


# ------------------------------------------------------------------ answers

def blank_submission(unit_id, exam):
    """按客户端 buildSubmitData 的规则构造一份全空答卷。"""
    import re
    body = {"unitId": unit_id, "channel": exam.get("channel"), "parts": []}
    for p in exam.get("parts") or []:
        part = {"id": str(p["id"]), "groups": []}
        for g in p.get("groups") or []:
            grp = {"id": str(g["id"]), "type": g.get("type"), "questions": []}
            if g.get("questions"):
                for q in g["questions"]:
                    grp["questions"].append({"id": str(q.get("id") or ""), "qNumber": str(q.get("qNumber")),
                                             "userAnswer": "", "bookmarked": False})
            elif g.get("contentHtml"):
                for num in re.findall(r'placeholder="(\d+)"', g["contentHtml"]):
                    grp["questions"].append({"id": "", "qNumber": str(num), "userAnswer": "", "bookmarked": False})
            if grp["questions"]:
                part["groups"].append(grp)
        if part["groups"]:
            body["parts"].append(part)
    return body


def _walk_questions(x, out):
    if isinstance(x, dict):
        if "rightAnswer" in x and ("qNumber" in x or "questionNumber" in x):
            out.append(x)
        for v in x.values():
            _walk_questions(v, out)
    elif isinstance(x, list):
        for v in x:
            _walk_questions(v, out)
    return out


def extract_attempt_id(resp):
    if isinstance(resp, (str, int)):
        return str(resp)
    if isinstance(resp, dict):
        for k in ("attemptId", "resultId", "id"):
            if resp.get(k):
                return str(resp[k])
        for v in resp.values():
            if isinstance(v, dict):
                r = extract_attempt_id(v)
                if r:
                    return r
    return None


def harvest_unit(db, client, uid, reason="harvest"):
    row = db.execute("SELECT json, content_hash FROM unit_content WHERE unit_id=?", (uid,)).fetchone()
    if not row:
        raise ApiError("没有题目内容 %s" % uid)
    exam = json.loads(row["json"])
    body = blank_submission(uid, exam)
    if not body["parts"]:
        # 只有机经/背景材料、没有题目的单元，不交卷
        db.execute("INSERT OR REPLACE INTO answers(unit_id,attempt_id,content_hash,submit_json,review_json,fetched_at)"
                   " VALUES(?,?,?,?,?,?)", (uid, None, row["content_hash"], None, dumps({"skipped": "no_questions"}), now()))
        event(db, "answers_skipped", uid, "no_questions")
        db.commit()
        return 0, []
    resp = client.call("POST", "/practice/v1/attempts", body=body, auth=True,
                       interval=random.uniform(*SUBMIT_INTERVAL))
    attempt_id = extract_attempt_id(resp)
    if not attempt_id:
        raise ApiError("交卷响应里没有 attemptId: %s" % str(resp)[:200])
    review = client.call("GET", "/practice/v1/results/%s/review" % attempt_id, auth=True)
    if isinstance(review, dict) and isinstance(review.get("details"), list):
        qs = review["details"]
    else:
        qs = _walk_questions(review, [])
    # 批改结果里的 parts 与题目内容重复（每份约 500 KB），只保留逐题结果
    slim = review
    if isinstance(review, dict):
        slim = {k: v for k, v in review.items() if k not in ("parts",)}
        if isinstance(slim.get("attempt"), dict):
            slim["attempt"] = {k: v for k, v in slim["attempt"].items() if k != "parts"}
    ts = now()
    db.execute("INSERT OR REPLACE INTO answers(unit_id,attempt_id,content_hash,submit_json,review_json,fetched_at)"
               " VALUES(?,?,?,?,?,?)", (uid, attempt_id, row["content_hash"], dumps(resp), dumps(slim), ts))
    db.execute("DELETE FROM answer_keys WHERE unit_id=?", (uid,))
    keys = 0
    changed = []
    for q in qs:
        num = str(q.get("qNumber") or q.get("questionNumber"))
        ra = q.get("rightAnswer")
        if isinstance(ra, (list, dict)):
            ra = dumps(ra)
        db.execute("INSERT OR REPLACE INTO answer_keys(question_id,unit_id,part_id,q_number,right_answer,fetched_at)"
                   " VALUES(?,?,?,?,?,?)", (str(q.get("id") or q.get("questionId") or ""), uid,
                                            str(q.get("partId") or ""), num, ra, ts))
        keys += 1 if ra not in (None, "") else 0
    event(db, "answers_fetched", uid, "%s: %d keys" % (reason, keys))
    db.commit()
    return keys, changed


def sync_answers(db, client, stats, limit=None, no_cap=False):
    used = db.execute("SELECT COUNT(*) FROM events WHERE day=? AND kind='answers_fetched'", (today(),)).fetchone()[0]
    # no_cap：手动指定不受每日 100 篇的限制（交卷间隔照旧），每 50 篇再停 2 分钟
    quota = 100000 if no_cap else max(0, ANSWERS_PER_DAY - used)
    if limit is not None:
        quota = min(quota, limit)
    todo = [r[0] for r in db.execute(
        "SELECT c.unit_id FROM unit_content c JOIN units u ON u.unit_id=c.unit_id" +
        prio_join("c.unit_id") +
        " LEFT JOIN answers a ON a.unit_id=c.unit_id"
        " WHERE u.channel IN ('listening','reading') AND u.removed=0"
        " AND (a.unit_id IS NULL OR a.content_hash != c.content_hash)"
        " AND c.unit_id NOT IN (SELECT unit_id FROM events WHERE kind='answers_failed'"
        "   AND detail LIKE '%not found%' AND day >= ?)"
        " ORDER BY p.prio IS NULL, p.prio LIMIT ?",
        ((dt.date.today() - dt.timedelta(days=14)).isoformat(), quota))]
    ok = failed = 0
    for i, uid in enumerate(todo):
        if no_cap and i and i % 50 == 0:
            log("已取 %d/%d，休息 2 分钟" % (i, len(todo)))
            time.sleep(120)
        try:
            keys, _ = harvest_unit(db, client, uid)
            ok += 1
            log("答案 %s: %d 题" % (uid, keys))
        except AuthError:
            raise
        except EntitlementError:
            failed += 1
            break
        except ApiError as e:
            failed += 1
            log("答案拉取失败 %s: %s" % (uid, e))
            event(db, "answers_failed", uid, str(e)[:300])
            db.commit()
            if failed >= 3:
                log("连续失败过多，今天停止取答案")
                break
    stats["answers"] = {"fetched": ok, "failed": failed, "quota_left": quota - ok}


# -------------------------------------------------------------------- main

def _token_of(data):
    if isinstance(data, str):
        return data or None
    if isinstance(data, dict):
        for k in ("token", "accessToken", "studentToken"):
            if data.get(k):
                return str(data[k])
    return None


def renew_token(db, client):
    """App 登录的凭证定期续期，新凭证写回钥匙串。登录已失效时抛 AuthError。"""
    last = meta_get(db, "token_renewed_at")
    if last:
        try:
            if (dt.datetime.now() - dt.datetime.fromisoformat(last)).total_seconds() < RENEW_EVERY:
                return
        except ValueError:
            pass
    try:
        data = client.call("POST", "/user-auth/v1/session/renew", body={}, auth=True, timeout=15)
    except ApiError as e:
        log("登录续期失败（不影响本次同步）：%s" % e)
        return
    new = _token_of(data)
    if new and new != client.token:
        account = keychain_account()
        if account and keychain_save(account, new):
            client.token = new
            log("登录已续期")
        else:
            log("登录续期成功，但写回钥匙串失败，继续用原来的凭证")
    meta_set(db, "token_renewed_at", now())
    db.commit()


def run(mode, args):
    os.makedirs(DATA, exist_ok=True)
    lock = open(os.path.join(DATA, "sync.lock" if mode != "recheck" else "recheck.lock"), "w")
    # 单篇核对答案只发两次请求，不必等后台的完整同步结束；多个核对之间仍然排队
    try:
        fcntl.flock(lock, fcntl.LOCK_EX | (0 if mode == "recheck" else fcntl.LOCK_NB))
    except BlockingIOError:
        log("另一个同步任务正在运行，跳过")
        return 0
    db = open_db()
    token, source = load_token()
    client = Client(token)
    started = now()
    run_id = db.execute("INSERT INTO sync_runs(started_at,mode,status) VALUES(?,?,?)",
                        (started, mode, "running")).lastrowid
    db.commit()
    stats = {"token_source": source}
    status, error = "ok", None
    auth_lost = None
    if token and source == "keychain" and mode in ("daily", "sync"):
        # 续期失败说明登录已失效：本次照常同步不需要登录的目录和题目，答案留到重新登录后
        try:
            renew_token(db, client)
        except AuthError as e:
            auth_lost = str(e)
            token = client.token = None
    try:
        if mode in ("daily", "sync"):
            # 按“今天是否已完整同步过”区分，而不是按钟点：早上的定时因合盖错过、下午醒来补跑时仍做完整同步。
            # 非月初当天的第二次定时只补当天没用完的答案额度（额度用完就不发请求）；月初照旧再完整查一遍。
            full_done = db.execute(
                "SELECT COUNT(*) FROM sync_runs WHERE mode IN ('daily','sync') AND status='ok'"
                " AND started_at >= ? AND id != ?", (today(), run_id)).fetchone()[0] > 0
            if mode == "daily" and full_done and dt.date.today().day > 7:
                if token:
                    log("今天已完整同步过，这次只补答案")
                    sync_answers(db, client, stats)
                else:
                    status = "skipped"
            else:
                sync_catalog(db, client, stats)
                sync_content(db, client, stats, rolling=0 if full_done else ROLLING_PER_DAY)
                if token:
                    sync_writing(db, client, stats)
                    sync_answers(db, client, stats)
                else:
                    stats["auth"] = "missing"
        elif mode == "catalog":
            sync_catalog(db, client, stats)
        elif mode == "content":
            sync_content(db, client, stats, limit=args.limit)
        elif mode == "writing":
            sync_writing(db, client, stats, limit=args.limit)
        elif mode == "answers":
            sync_answers(db, client, stats, limit=args.limit, no_cap=args.no_daily_cap)
        elif mode == "recheck":
            # 模考交卷后一次核对多篇；请求间隔由 Client 控制
            stats["recheck"] = {}
            for uid in args.unit_id:
                keys, _ = harvest_unit(db, client, uid, reason="recheck")
                stats["recheck"][uid] = keys
    except AuthError as e:
        auth_lost = str(e)
    except Exception as e:
        status, error = "error", "%s\n%s" % (e, traceback.format_exc())
        log("同步出错：%s" % e)
    if auth_lost:
        status, error = "auth_error", auth_lost
        log("登录失效：%s。请在 IELTS Studio 的「题库同步」页重新登录后再同步。" % auth_lost)
        meta_set(db, "auth_error_at", now())
    elif status == "ok":
        meta_set(db, "auth_error_at", "")
    if MISSING_ENTITLEMENTS:
        meta_set(db, "entitlement_missing", ",".join(sorted(MISSING_ENTITLEMENTS)))
    elif status == "ok" and mode in ("daily", "sync", "answers", "writing"):
        meta_set(db, "entitlement_missing", "")
    stats["requests"] = client.requests
    db.execute("UPDATE sync_runs SET finished_at=?, status=?, summary=?, error=? WHERE id=?",
               (now(), status, dumps(stats), error, run_id))
    db.commit()
    log("%s 完成：%s %s" % (mode, status, dumps(stats)))
    return 0 if status in ("ok", "skipped") else 1


def status_json():
    if not os.path.exists(BANK_DB):
        return {"ready": False}
    db = open_db()
    q = lambda sql, *a: db.execute(sql, a).fetchone()[0]
    last = db.execute("SELECT * FROM sync_runs WHERE status!='running' ORDER BY id DESC LIMIT 1").fetchone()
    running = db.execute("SELECT * FROM sync_runs WHERE status='running' ORDER BY id DESC LIMIT 1").fetchone()
    return {
        "ready": True,
        "units": {r[0]: r[1] for r in db.execute(
            "SELECT channel, COUNT(*) FROM units WHERE removed=0 GROUP BY channel")},
        "content": q("SELECT COUNT(*) FROM unit_content"),
        "answers": q("SELECT COUNT(*) FROM answers"),
        "answersToday": q("SELECT COUNT(*) FROM events WHERE day=? AND kind='answers_fetched'", today()),
        "lastRun": dict(last) if last else None,
        "running": dict(running) if running else None,
        "authError": meta_get(db, "auth_error_at") or None,
        "tokenAvailable": load_token()[0] is not None,
        "tokenSource": load_token()[1],
        "entitlementMissing": [x for x in (meta_get(db, "entitlement_missing") or "").split(",") if x],
    }


def main():
    ap = argparse.ArgumentParser(description="IELTS Studio 题库同步")
    sub = ap.add_subparsers(dest="cmd", required=True)
    for name in ("daily", "sync", "catalog", "status"):
        sub.add_parser(name)
    for name in ("content", "writing", "answers"):
        p = sub.add_parser(name)
        p.add_argument("--limit", type=int, default=None)
        if name == "answers":
            p.add_argument("--no-daily-cap", action="store_true", help="不受每日 100 篇限制（手动使用）")
    p = sub.add_parser("recheck")
    p.add_argument("unit_id", nargs="+")
    args = ap.parse_args()
    if args.cmd == "status":
        print(dumps(status_json()))
        return 0
    return run(args.cmd, args)


if __name__ == "__main__":
    sys.exit(main())
