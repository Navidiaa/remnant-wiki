#!/usr/bin/env python3
"""Edit individual offline catalog entries without a SQLite GUI. Python 3.9+."""
import argparse
import hashlib
import json
from pathlib import Path
import sqlite3
import sys
import unicodedata

ROOT = Path(__file__).resolve().parent.parent
DEFAULT = ROOT / "Shared/Resources/Guide.sqlite"


def compact(value):
    return json.dumps(value, ensure_ascii=False, separators=(",", ":"))


def normalize(value):
    text = unicodedata.normalize("NFKC", value).lower()
    return "".join(c for c in text if c.isalnum()).replace("索巴尼", "索瓦尼")


def unpack(row):
    key, kind, name, alias, fields = row
    fingerprint = hashlib.sha256(compact(row).encode()).hexdigest()
    return dict(id=key, kind=kind, revision=fingerprint, name=name, alias=alias, fields=json.loads(fields))


def entry(db, key):
    row = db.execute("SELECT id,kind,name,alias,fields FROM entry WHERE id=?", (key,)).fetchone()
    if not row:
        raise ValueError(f"找不到条目 {key}")
    return unpack(row)


def search_columns(doc):
    values = "".join(pair[1] for pair in doc["fields"])
    name, alias = doc["name"], doc["alias"]
    return normalize(name), normalize(alias), normalize(doc["kind"] + name + alias + values)


def validate(doc, original):
    if set(doc) != set(original):
        raise ValueError("请保留导出文件的全部属性，不要新增顶层属性")
    if any(doc[k] != original[k] for k in ("id", "kind", "revision")):
        raise ValueError("记录已经变化，或标识被修改。请重新导出")
    if (not isinstance(doc["name"], str) or not doc["name"].strip()
            or not isinstance(doc["alias"], str)):
        raise ValueError("name 必须有内容，alias 须为字符串")
    if (not isinstance(doc["fields"], list) or not doc["fields"]
            or not all(isinstance(pair, list) and len(pair) == 2
                       and all(isinstance(s, str) for s in pair) and pair[0].strip()
                       for pair in doc["fields"])):
        raise ValueError('fields 应为 [["字段名","内容"], ...]，数字也要加引号')
    if "\\u0000" in compact(doc):
        raise ValueError("条目包含空字符")


def apply(db, doc):
    if not isinstance(doc, dict) or not isinstance(doc.get("id"), str):
        raise ValueError("需要一条导出的 JSON 记录")
    key = doc["id"]
    with db:
        db.execute("BEGIN IMMEDIATE")
        original = entry(db, key)
        validate(doc, original)
        if doc == original:
            print("内容未变化")
            return
        for field, in db.execute("SELECT field FROM measure WHERE entry=?", (key,)).fetchall():
            values = [v for k, v in doc["fields"] if k == field]
            if len(values) != 1:
                raise ValueError(f"请保留单个数值字段 {field}")
            number = int(values[0])
            db.execute("UPDATE measure SET number=? WHERE entry=? AND field=?", (number, key, field))
        db.execute("UPDATE entry SET name=?,alias=?,fields=? WHERE id=?",
                   (doc["name"], doc["alias"], compact(doc["fields"]), key))
        db.execute("INSERT OR REPLACE INTO search VALUES(?,?,?,?)", (key, *search_columns(doc)))
        version = json.loads(db.execute("SELECT value FROM metadata WHERE key='version'").fetchone()[0])
        suffix = hashlib.sha256((version + compact(doc)).encode()).hexdigest()[:12]
        db.execute("UPDATE metadata SET value=? WHERE key='version'",
                   (compact(version.split("+")[0] + "+" + suffix),))
        integrity(db)
    print(f"已更新 {key} 及搜索索引。再次编辑请重新导出")


def integrity(db):
    if db.execute("PRAGMA integrity_check").fetchall() != [("ok",)]:
        raise ValueError("数据库完整性检查失败")
    if db.execute("PRAGMA foreign_key_check").fetchone():
        raise ValueError("数据库存在无效外键")


def check(db):
    integrity(db)
    total = 0
    for row in db.execute("""SELECT e.id,e.kind,e.name,e.alias,e.fields,s.name,s.alias,s.body
                           FROM entry e LEFT JOIN search s ON e.id=s.id"""):
        doc = unpack(row[:5])
        if search_columns(doc) != row[5:]:
            raise ValueError(f"{doc['id']} 搜索索引与内容不一致")
        total += 1
    if total != db.execute("SELECT count(*) FROM search").fetchone()[0]:
        raise ValueError("搜索索引记录数不一致")
    for key, field, number, fields in db.execute(
            "SELECT entry,field,number,fields FROM measure m JOIN entry e ON m.entry=e.id"):
        if int(dict(json.loads(fields))[field]) != number:
            raise ValueError(f"{key} 排序字段 {field} 不一致")
    res = ROOT / "Resources/Walkthrough"
    guide = json.loads((res / "guide.json").read_text(encoding="utf-8"))
    quests = guide["quests"]
    ids = {q["id"] for q in quests}
    if len(ids) != len(quests) or len({q["number"] for q in quests}) != len(quests):
        raise ValueError("重复的支线 ID 或编号")
    for quest in quests:
        if not set(quest["dependency_ids"]) <= ids:
            raise ValueError(f"{quest['id']} 引用了未知任务")
    for path in res.rglob("*.json"):
        json.loads(path.read_text(encoding="utf-8"))
    print(f"检查通过，{total} 条图鉴记录，{len(quests)} 个支线任务")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--db", type=Path, default=DEFAULT, help="指定数据库副本")
    sub = parser.add_subparsers(dest="command", required=True)
    sub.add_parser("check", help="检查数据库、索引、支线与 JSON")
    sub.add_parser("find", help="按名称或别名搜索前 30 项").add_argument("keyword")
    export = sub.add_parser("export", help="导出单条 JSON")
    export.add_argument("id")
    export.add_argument("--out", type=Path)
    sub.add_parser("apply", help="读取修改后的 JSON 并更新条目").add_argument("file", type=Path)
    args = parser.parse_args()
    mode = "rw" if args.command == "apply" else "ro"
    db = sqlite3.connect(args.db.resolve().as_uri() + "?mode=" + mode, uri=True)
    try:
        db.execute("PRAGMA foreign_keys=ON")
        if args.command == "check":
            check(db)
        elif args.command == "find":
            term = normalize(args.keyword)
            if not term:
                raise ValueError("请输入名称或别名")
            for row in db.execute("""SELECT e.id,e.kind,e.name,e.alias FROM entry e JOIN search s ON e.id=s.id
                                  WHERE instr(s.name,?) OR instr(s.alias,?)
                                  ORDER BY s.name=? DESC,e.sequence,e.id LIMIT 30""", (term, term, term)):
                print("\t".join(row))
        elif args.command == "export":
            text = json.dumps(entry(db, args.id), ensure_ascii=False, indent=2)
            if args.out:
                args.out.parent.mkdir(exist_ok=True, parents=True)
                with args.out.open("x", encoding="utf-8") as f:
                    print(text, file=f)
            else:
                print(text)
        else:
            apply(db, json.loads(args.file.read_text(encoding="utf-8")))
    finally:
        db.close()


if __name__ == "__main__":
    try:
        main()
    except (OSError, ValueError, sqlite3.Error, OverflowError, KeyError, TypeError) as exc:
        sys.exit(f"操作未完成：{exc}")
