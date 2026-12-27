"""Generate the bounded formation calculator from the local supported game."""
import argparse
import json
import struct
from pathlib import Path
import zlib
from capstone import Cs, CS_ARCH_ARM64, CS_MODE_ARM
from capstone.arm64 import ARM64_OP_REG, ARM64_OP_IMM, ARM64_OP_MEM
from unicorn import UC_HOOK_BLOCK, UC_HOOK_MEM_READ
from party_native import GameFormationRefresh, SAVED, layout
from party_save import read_squads

CONDS = dict(eq=0, ne=1, hs=2, lo=3, mi=4, pl=5, vs=6, vc=7, hi=8, ls=9, ge=10, lt=11, gt=12, le=13)
CONDS.update(cs=2, cc=3)


def translate(i):
    m, ops = i.mnemonic, i.operands

    def reg(name, wide=False):
        if name.endswith("zr") or name[0] in "qdvs" and name != "sp":
            return "0"
        num = dict(sp=31, wsp=31, lr=30, fp=29).get(name)
        if num is None:
            num = int(name[1:])
        return ("" if wide or not name.startswith("w") else "(uint32_t)") + f"cpu->r[{num}]"

    def name(o):
        return i.reg_name(o.reg)

    def shift(value, o):
        if o.ext:
            value = {3: f"(uint32_t)({value})", 7: f"(uint64_t)(int64_t)(int32_t)({value})"}[o.ext]
        if o.shift.value:
            operator = {1: "<<", 3: ">>", 4: ">>"}[o.shift.type]
            if o.shift.type == 4:
                value = f"(int64_t)({value})"
            value = f"(({value}) {operator} {o.shift.value})"
        return value

    def val(o):
        if o.type == ARM64_OP_IMM:
            value = f"UINT64_C(0x{o.imm & ((1 << 64)-1):x})"
        elif o.type == ARM64_OP_REG:
            value = reg(name(o))
        else:
            raise ValueError(i.op_str)
        return shift(value, o)

    def write(o, expr):
        r = name(o)
        if r.endswith("zr"):
            return ""
        return f"{reg(r, True)} = {'(uint32_t)' if r.startswith('w') else ''}({expr}); "

    def cond():
        return f"condition(cpu, {CONDS[i.op_str.split(', ')[-1]]})"

    nextpc = i.address + 4
    step = f"pc = 0x{nextpc:x}; break;"
    if m == "ret":
        return "pc = (uint32_t)cpu->r[30]; break;"
    if m == "br":
        return f"pc = (uint32_t){val(ops[0])}; break;"
    if m in ("b", "bl"):
        return (f"cpu->r[30] = 0x{nextpc:x}; " if m == "bl" else "") + f"pc = {val(ops[-1])}; break;"
    if m.startswith("b.") or m in ("cbz", "cbnz", "tbnz", "tbz"):
        if m.startswith("b."):
            test = f"condition(cpu, {CONDS[m[2:]]})"
        else:
            tested = val(ops[0]) if m[0] == "c" else f"({val(ops[0])} & (UINT64_C(1) << {val(ops[1])}))"
            test = f"{tested} {'!=' if 'nz' in m else '=='} 0"
        return f"pc = ({test}) ? {val(ops[-1])} : 0x{nextpc:x}; break;"
    if m in ("cmp", "cmn", "ccmp"):
        width = 32 if name(ops[0]).startswith("w") else 64
        call = f"compare(cpu, {val(ops[0])}, {val(ops[1])}, {width}, {str(m == 'cmn').lower()}); "
        return (f"if ({cond()}) {call} else cpu->flags = {val(ops[2])}; " if m == "ccmp" else call) + step
    if m.startswith(("ld", "st")):
        count = 2 if m in ("ldp", "stp") else 1
        mem = ops[count]
        assert mem.type == ARM64_OP_MEM
        base = reg(i.reg_name(mem.mem.base))
        offset = shift(reg(i.reg_name(mem.mem.index)), mem) if mem.mem.index else str(mem.mem.disp)
        width = {"ldrb":1,"strb":1,"ldrsb":1,"ldrh":2,"strh":2,"ldrsh":2,"ldrsw":4}.get(m)
        if width is None:
            width = 16 if name(ops[0]).startswith("q") else 4 if name(ops[0]).startswith("w") else 8
        result = f"address = {base} + ({offset}); "
        if i.writeback:
            result += f"{base} = " + (f"{base} + {val(ops[count+1])}; " if len(ops) > count+1 else "address; ")
        for index in range(count):
            address = f"address + {index * width}"
            if m.startswith("ld"):
                cast = f"(int64_t)(int{width*8}_t)" if m in ("ldrsw", "ldrsb", "ldrsh") else ""
                result += write(ops[index], f"{cast}get(cpu, {address}, {width})")
            else:
                result += f"put(cpu, {address}, {val(ops[index])}, {min(8,width)}); "
                if width == 16:
                    result += f"put(cpu, {address} + 8, 0, 8); "
        return result + step
    if m == "movi":
        assert ops[1].imm == 0
        return step
    p = [val(o) for o in ops]
    arithmetic = dict(add="+", sub="-", mul="*", orr="|", eor="^", bic="& ~", lsr=">>")
    arithmetic["and"] = "&"
    if m in ("mov", "adrp", "adr"):
        expr = p[1]
    elif m == "movk":
        expr = f"({p[0]} & ~(UINT64_C(65535) << {ops[1].shift.value})) | {p[1]}"
    elif m in arithmetic:
        expr = f"({p[1]}) {arithmetic[m]} ({p[2]})"
    elif m == "asr":
        cast = "int32_t" if name(ops[1]).startswith("w") else "int64_t"
        expr = f"(({cast})({p[1]})) >> {p[2]}"
    elif m == "sxtw":
        expr = f"(int64_t)(int32_t)({p[1]})"
    elif m == "smull":
        expr = f"(int64_t)(int32_t)({p[1]}) * (int32_t)({p[2]})"
    elif m == "madd":
        expr = f"(uint64_t)({p[1]}) * ({p[2]}) + ({p[3]})"
    elif m == "sdiv":
        expr = f"signed_divide({p[1]}, {p[2]})"
    elif m in ("cset", "cinc"):
        expr = cond() if m == "cset" else f"{p[1]} + {cond()}"
    elif m in ("csel", "csinc", "csinv"):
        other = f"{p[2]} + 1" if m == "csinc" else f"~({p[2]})" if m == "csinv" else p[2]
        expr = f"{cond()} ? ({p[1]}) : ({other})"
    else:
        raise ValueError((hex(i.address), m, i.op_str))
    return write(ops[0], expr) + step


def build(game, fixtures, output):
    disassembler = Cs(CS_ARCH_ARM64, CS_MODE_ARM)
    disassembler.detail = True
    blocks = {}
    used_tables = set(SAVED)
    for path in fixtures:
        raw = zlib.decompress(path.read_bytes())
        engine = GameFormationRefresh(game, raw)
        def track(cpu, address, length, _):
            key = (address, length)
            if key not in blocks:
                blocks[key] = list(disassembler.disasm(bytes(cpu.mem_read(address,length)),address))
        def track_tables(cpu, access, address, length, value, _):
            if engine.manager <= address < engine.manager + 1024 * 64:
                used_tables.add((address - engine.manager) // 64)
        engine.cpu.hook_add(UC_HOOK_BLOCK, track)
        engine.cpu.hook_add(UC_HOOK_MEM_READ, track_tables)
        for i, squad in enumerate(read_squads(raw)):
            if any(n is not None for n in squad["slots"]):
                engine.call(0x274d280, i)
        engine.call(0x274c8c0, 4)
        engine.call(0x274c900, 4)
    instructions = {i.address:i for block in blocks.values() for i in block}
    inc = output / "Sources/PartyNativeProgram.inc"
    program = "// Generated by tools/build_party_native.py.\n" + "".join(
        f"case 0x{address:x}: {translate(i)}\n" for address, i in sorted(instructions.items()))
    data = game / "drop-tables/resources_patched"
    result = bytearray(engine.cpu.mem_read(0x5268000,32768))
    arena = 0x8100000
    for table in json.loads((data/"table_schema.json").read_text()):
        tid, stride, count = (table[k] for k in ("id","stride","count"))
        blob = (data/"tables"/f"{tid:03x}_{table['name']}.bin").read_bytes()
        if not blob:
            continue
        if tid not in used_tables:
            arena += (len(blob)+15)&~15
            continue
        mapping, packed = layout(table) if tid in SAVED else ([],0)
        result.extend(struct.pack("<8I",tid,arena,stride,count,SAVED.get(tid,(0,))[0],packed,len(mapping),len(blob)))
        result.extend(blob)
        for field in mapping:
            result.extend(struct.pack("<3H",*field))
        arena += (len(blob)+15)&~15
    # Finish reading and validating all input tables before replacing either output.
    runtime = output / "Resources/Walkthrough/party-runtime.bin"
    runtime.write_bytes(result)
    inc.write_text(program)


if __name__ == "__main__":
    cli = argparse.ArgumentParser(description=__doc__)
    cli.add_argument("game",type=Path)
    cli.add_argument("fixtures",nargs="+",type=Path)
    args = cli.parse_args()
    build(args.game,args.fixtures,Path(__file__).resolve().parents[1])
