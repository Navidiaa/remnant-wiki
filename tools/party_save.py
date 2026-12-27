"""Create a new manual slot, preserving the source save and matching mod sidecars."""
import base64
import datetime
import fcntl
import hashlib
import json
import os
from pathlib import Path
import struct
import subprocess
import sys
import tempfile
import uuid
import zlib

from party_native import GameFormationRefresh

SIZE = 1736320
UNIT = 0x419cc
UNION = 0x29c6c


def check(condition, message):
    if not condition:
        raise ValueError(message)


def word(data, offset):
    return struct.unpack_from("<H", data, offset)[0]


def read_squads(data):
    return [dict(formation=word(data, UNION + 84*i + 8),
                 slots=[None if n == 65535 else n for n in struct.unpack_from("<5H", data, UNION + 84*i + 12)])
            for i in range(5)]


def validated(data, squads, rules):
    check(len(data) == SIZE and data[:8] == b"SAVE\x01\0\0\0"
          and struct.unpack_from("<I", data, 8)[0] == SIZE
          and hashlib.sha1(data[32:]).digest() == data[12:32], "源存档版本或校验不匹配。")
    check(len(squads) == 5 and all(len(s["slots"]) == 5 for s in squads), "站位格式不正确。")
    original = read_squads(data)
    seen = set()
    bag = {struct.unpack_from("<I", data, i)[0] for i in range(0x249ec, 0x299d8, 12) if data[i+4]}
    tiers = {t["id"]:t for t in rules["tiers"]}
    max_squads, _, max_members, max_leaders = data[0x299d8:0x299dc]
    leaders = 0
    for i, squad in enumerate(squads):
        active = [n for n in squad["slots"] if n is not None]
        if data[UNION + i*84 + 82] or any(n is not None and n >= 404 for n in original[i]["slots"]):
            check(squad == original[i], "剧情固定小队无法更改。")
        if not active:
            continue
        check(i < max_squads and squad["slots"][0] is not None, "请在已开放的小队中设置队长。")
        totals = [0]*13
        for n in active:
            check(type(n) is int and 0 <= n < 404 and n not in seen, "存在重复或无效的队员。")
            u = UNIT + n*420
            check(data[u+1] == 1 and data[u+8] in (0,1,2,3,4,255), "这名队员当前不能编入小队。")
            leaders += data[u+2] == 1
            if n == squad["slots"][0]:
                check(data[u+2] == 1, "所选角色无法担任队长。")
            seen.add(n)
            flags = rules["traits"].get(str(word(data,u+4)))
            check(flags is not None, "此队员的阵型能力尚未收录。")
            totals = [a+b for a,b in zip(totals, flags)]
        tier = tiers.get(squad["formation"])
        check(tier and tier["scroll"] in bag and all(a>=b for a,b in zip(totals,tier["needs"])),
              "阵型或阵型等级尚未解锁，请重新选择阵型。")
    check(0 < len(seen) <= max_members and leaders <= max_leaders, "人数超过当前剧情允许的上限，或没有出战队员。")
    return original


def rebuild(raw, squads, rules, game, slot):
    original = validated(raw, squads, rules)
    data = bytearray(raw)
    previous = {n for row in original for n in row["slots"] if n is not None}
    active = {n for row in squads for n in row["slots"] if n is not None}
    for n in previous - active:
        data[UNIT+n*420+8] = 255
    for i, squad in enumerate(squads):
        row = UNION + i*84
        ids = squad["slots"]
        enabled = any(n is not None for n in ids)
        data[row] = int(enabled)
        if enabled:
            struct.pack_into("<H", data, row+8, squad["formation"])
        struct.pack_into("<5H", data, row+12, *(65535 if n is None else n for n in ids))
        for n in ids:
            if n is not None:
                data[UNIT+n*420+8] = i
    engine = GameFormationRefresh(game,data)
    engine.refresh(data,squads)
    for i,(before,after) in enumerate(zip(original,squads)):
        if any(n is not None for n in before["slots"]) and all(n is None for n in after["slots"]):
            engine.call(0x274c8c0,i)
            engine.call(0x274c900,i)
            engine.copy_back(data,237,i)
    now = datetime.datetime.now()
    data[32:39] = bytes((slot,now.year-2000,now.month,now.day,now.hour,now.minute,now.second))
    data[12:32] = hashlib.sha1(data[32:]).digest()
    validated(data,squads,rules)
    check(all(a["slots"]==b["slots"] and (all(n is None for n in a["slots"]) or a["formation"]==b["formation"])
              for a,b in zip(read_squads(data),squads)), "回读阵容与草稿不一致。")
    return zlib.compress(data)


def digest(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def game_closed(folder):
    state = subprocess.run(["/usr/bin/pgrep","-x","dmhost"],capture_output=True).returncode
    if state == 1:
        return
    listing = subprocess.run(["/usr/bin/pgrep","-x","dmhost"],capture_output=True,text=True)
    check(listing.returncode in (0,1), "无法确认游戏是否正在存档。")
    for pid in listing.stdout.split():
        process = subprocess.run(["/bin/ps","eww","-p",pid,"-o","command="],capture_output=True,text=True)
        line = process.stdout
        if process.returncode == 0 and "DM_SAVE=" in line:
            mounted = "DM_SAVE=" + str(folder)
            if mounted + " " not in line and not line.rstrip().endswith(mounted):
                continue
        check(not line.strip(), "请先在 Mac 游戏里保存并退出，再保存编队。")


def write_slot(folder, command, rules_path, game):
    source, key = command["source"], str(uuid.UUID(command["id"]))
    target = command.get("target")
    overwrite = command.get("overwriteSource") is True
    check(type(source) is int and 0 <= source < 100, "无效的源存档。")
    if overwrite:
        check(target is None or type(target) is int and target == source, "目标槽须为原存档。")
    else:
        check(target is None or type(target) is int and 1 <= target < 100 and source != target, "需要空的手动槽。")
    saved_message = "已保存到原存档并保留备份。请重新启动游戏并读取原槽。"
    # Native load menu has twenty pages of five entries, starting at autosave 0.
    path = lambda slot: folder / f"savegame{slot:02d}"
    state = folder.parent / ".wiki-party-edits"
    state.mkdir(mode=0o700,exist_ok=True)
    with (state/"lock").open("a") as lock:
        fcntl.flock(lock,fcntl.LOCK_EX)
        receipt = state / (key + ".json")
        source_hash = base64.b64decode(command["fingerprint"],validate=True).hex()
        fields = [source,source_hash,command["squads"]]
        if overwrite:
            fields.append(overwrite)
        identity = hashlib.sha256(json.dumps(fields,sort_keys=True).encode()).hexdigest()
        if receipt.exists():
            done = json.loads(receipt.read_text())
            check(done["identity"] == identity, "请求已变更，请重新预览。")
            if path(done["slot"]).exists() and digest(path(done["slot"])) == done["hash"]:
                return dict(slot=done["slot"],message=saved_message if overwrite else f"已另存到手动槽 {done['slot']}。")
        check(path(source).is_file() and digest(path(source)) == source_hash, "源存档已更新，请刷新后重新预览。")
        packed = path(source).read_bytes()
        check(hashlib.sha256(packed).hexdigest() == source_hash, "源存档已更新，请刷新后重新预览。")
        check(len(packed) <= 2*1024*1024, "存档超出预期大小。")
        stream = zlib.decompressobj()
        raw = stream.decompress(packed,SIZE+1)
        check(stream.eof and not stream.unused_data, "存档不完整。")
        rules = json.loads(rules_path.read_text())
        validated(raw,command["squads"],rules)
        if target is None:
            if overwrite:
                return dict(slot=source,message="可原地保存")
            empty = next((slot for slot in range(1,100) if not os.path.lexists(path(slot))),None)
            check(empty is not None, "没有空的手动存档槽。")
            return dict(slot=empty,message="可另存")
        check(overwrite or not os.path.lexists(path(target)), "目标槽已被占用，请重新预览。")
        game_closed(folder)
        new = rebuild(raw,command["squads"],rules,game,target)
        sha = hashlib.sha256(new).hexdigest()
        # Stage metadata first. Native loaders only accept metadata matching the final slot hash.
        with tempfile.TemporaryDirectory(dir=state) as temp:
            stage = Path(temp)
            (stage/"save").write_bytes(new)
            check(zlib.decompress((stage/"save").read_bytes())[32] == target, "新存档回读失败。")
            sidecars = folder / ".tlr-mod"
            metadata = {}
            for kind in ("tracking","bestiary"):
                old = sidecars/f"{kind}-{source:02d}.json"
                if old.exists():
                    info = json.loads(old.read_text())
                    if info.get("sha256") == source_hash and info.get("slot") == source:
                        info.update(slot=target,sha256=sha)
                        metadata[sidecars/f"{kind}-{target:02d}.json"] = json.dumps(info,ensure_ascii=False).encode()
            game_closed(folder)
            check(digest(path(source))==source_hash and (overwrite or not os.path.lexists(path(target))), "存档已发生变化，请重新预览。")
            if overwrite:
                backup = state / f"backup-{source:02d}-{uuid.uuid4()}"
                backup.mkdir()
                (backup/path(source).name).write_bytes(packed)
                for dest in metadata:
                    (backup/dest.name).write_bytes(dest.read_bytes())
            published = []
            try:
                for i,(dest,payload) in enumerate(metadata.items()):
                    temp_file = stage/f"side-{i}"
                    temp_file.write_bytes(payload)
                    os.replace(temp_file,dest)
                    published.append(dest)
                (stage/"receipt").write_text(json.dumps(dict(identity=identity,slot=target,hash=sha)))
                os.replace(stage/"receipt",receipt)
                if overwrite:
                    check(digest(path(source)) == source_hash, "源存档已更新，请刷新后重新预览。")
                    os.replace(stage/"save",path(source))
                else:
                    os.link(stage/"save",path(target))
            except Exception:
                if overwrite:
                    for dest in published:
                        os.replace(backup/dest.name,dest)
                raise
            check(digest(path(target))==sha, "目标槽回读失败。")
            return dict(slot=target,message=saved_message if overwrite else f"已另存到手动槽 {target}。在游戏的读取菜单选择该槽即可。")


if __name__ == "__main__":
    try:
        result = write_slot(Path(sys.argv[1]),json.load(sys.stdin),Path(sys.argv[2]),Path(sys.argv[3]))
    except ValueError as error:
        result = dict(message=str(error))
    except Exception as error:
        print(type(error).__name__,file=sys.stderr)
        result = dict(message="Mac 无法保存编队，请重新读取存档。")
    print(json.dumps(result,ensure_ascii=False))
