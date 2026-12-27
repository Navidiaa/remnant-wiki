"""Run SAVE v1 formation refresh in an isolated ARM64 interpreter using this Mac build."""
import hashlib
import json
import struct
from pathlib import Path

from unicorn import Uc, UC_ARCH_ARM64, UC_MODE_ARM, UC_PROT_READ, UC_PROT_EXEC
from unicorn.arm64_const import UC_ARM64_REG_X0, UC_ARM64_REG_LR, UC_ARM64_REG_SP, UC_ARM64_REG_PC

ELF_HASH = "e884d2c8fa764b5cebd03cde398d42491d33acdaa5d9b535b175b7f25537692f"
# t_party_item, t_system_work, t_union_param, t_unit_equipment_weapon, t_unit_param
SAVED = {233: (0x249ec, 12), 234: (0x299d8, None), 237: (0x29c6c, 84),
         242: (0x29f0c, 120), 245: (0x419cc, 420)}
WIDTH = {3: 4, 4: 1, 5: 2, 6: 4, 7: 1, 8: 2, 9: 4}


def layout(table):
    pos = bits = 0
    mapping = []
    for field in table["fields"]:
        if not field["flags"] & 4:
            continue
        _, offset, count, _, _, _, kind = field["header"]
        if kind == 10:
            if bits % 8 == 0:
                mapping.append((pos, offset, 1))
                pos += 1
            bits += count
            continue
        bits = 0
        size = WIDTH[kind] * count
        mapping.append((pos, offset, size))
        pos += size
    return mapping, (pos + 3) & ~3


class GameFormationRefresh:
    def __init__(self, root, saved):
        executable = (root / "main.elf").read_bytes()
        if hashlib.sha256(executable).hexdigest() != ELF_HASH:
            raise ValueError("当前游戏版本的编队格式尚未验证。")
        self.cpu = Uc(UC_ARCH_ARM64, UC_MODE_ARM)
        self.cpu.mem_map(0, 0x8000000)
        # ELF program segments have guest-relative addresses.
        phoff, = struct.unpack_from("<Q", executable, 32)
        size, count = struct.unpack_from("<HH", executable, 54)
        for i in range(count):
            kind, _, off, address, _, length, _, _ = struct.unpack_from("<IIQQQQQQ", executable, phoff + i * size)
            if kind == 1:
                self.cpu.mem_write(address, executable[off:off + length])
        self.cpu.mem_protect(0, 0x3aeb000, UC_PROT_READ | UC_PROT_EXEC)
        self.cpu.mem_map(0x8000000, 0x3000000)
        self.manager = 0x8010000
        for adr, dest in [(0x6b66db0,0x8000000),(0x8000000,0x8000100),
                          (0x8000128,0x8000200),(0x8000228,self.manager)]:
            self.cpu.mem_write(adr, struct.pack("<Q", dest))
        self.slices = {}
        data = root / "drop-tables/resources_patched"
        pointer = 0x8100000
        for table in json.loads((data / "table_schema.json").read_text()):
            tid, stride, rows = (table[k] for k in ("id","stride","count"))
            desc = self.manager + tid * 64
            self.cpu.mem_write(desc + 8, struct.pack("<ii", stride, rows))
            self.cpu.mem_write(desc + 48, struct.pack("<Q", pointer))
            blob = bytearray((data / "tables" / f"{tid:03x}_{table['name']}.bin").read_bytes())
            if tid in SAVED:
                start, expected = SAVED[tid]
                mapping, packed = layout(table)
                if expected and packed != expected:
                    raise ValueError("游戏数据表布局不匹配。")
                for i in range(rows):
                    for offset, native, size in mapping:
                        at = start + i * packed + offset
                        blob[i*stride+native:i*stride+native+size] = saved[at:at+size]
                self.slices[tid] = (pointer, stride, start, packed, mapping)
            self.cpu.mem_write(pointer, bytes(blob))
            pointer += (len(blob) + 15) & ~15
        if pointer >= 0xafd0000:
            raise ValueError("游戏数据表超出预期范围。")

    def call(self, address, argument):
        self.cpu.reg_write(UC_ARM64_REG_X0, argument)
        self.cpu.reg_write(UC_ARM64_REG_SP, 0xaff0000)
        self.cpu.reg_write(UC_ARM64_REG_LR, 0xafe0000)
        self.cpu.emu_start(address, 0xafe0000, timeout=350000, count=1500000)
        if self.cpu.reg_read(UC_ARM64_REG_PC) != 0xafe0000:
            raise ValueError("原生编队计算未完成。")

    def copy_back(self, saved, table, row):
        pointer, stride, start, packed, mapping = self.slices[table]
        blob = self.cpu.mem_read(pointer + row*stride, stride)
        for offset, native, size in mapping:
            at = start + row*packed + offset
            saved[at:at+size] = blob[native:native+size]

    def refresh(self, saved, squads):
        for i, squad in enumerate(squads):
            members = [n for n in squad["slots"] if n is not None]
            if members:
                self.call(0x274d280, i)
                for n in members:
                    self.copy_back(saved, 245, n)
                self.copy_back(saved, 237, i)
