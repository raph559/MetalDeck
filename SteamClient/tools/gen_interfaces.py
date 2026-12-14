#!/usr/bin/env python3
"""Writes MetalDeck's own Steamworks interface tables from Proton's lsteamclient description.

Usage: gen_interfaces.py PROTON/lsteamclient/unix_private_generated.h SteamClient/src

Reads each `struct u_ISteam<Family>_<Version>` (method order and normalized types, as Proton's generator
writes them) and writes generated.h (the prototypes of the methods MetalDeck serves, from implemented.txt)
and generated.c (one vtable per interface version: served methods, or a stub per slot that logs and answers
"unavailable"). Nothing from the header is copied: method names only match implemented.txt to slots here,
and the output keeps the interface version strings, the slot order and the return types.
"""
import re
import sys
from pathlib import Path

# Return types returned in registers on x86-64 (<= 16 bytes) and through hidden sret + ret $4 on i386.
# Sizes match the packed Steamworks headers (#pragma pack(push, 1) on Input/Controller action structs).
REGISTER_STRUCTS = {
    "CSteamID": 8,
    "CGameID": 8,
    "InputDigitalActionData_t": 2,
    "ControllerDigitalActionData_t": 2,
    "InputAnalogActionData_t": 13,
    "ControllerAnalogActionData_t": 13,
}
MEMORY_STRUCTS = {"InputMotionData_t": 40, "ControllerMotionData_t": 40, "SteamIPAddress_t": 20}
FLOATS = {"float", "double"}
SCALARS = {"void", "int8_t", "uint8_t", "int16_t", "uint16_t", "int32_t", "uint32_t", "int64_t", "uint64_t",
           "float", "double"}


def parse(header: str):
    versions = []
    for match in re.finditer(r"^struct u_(ISteam[A-Za-z0-9]+)_([A-Za-z0-9_]+)\n\{\n#ifdef __cplusplus\n(.*?)\n#endif",
                             header, re.S | re.M):
        family, version, body = match.groups()
        methods = []
        for line in body.splitlines():
            line = line.strip()
            if line.startswith("virtual ~"):
                methods += [("~destructor", "void", ""), ("~deleting_destructor", "void", "")]
                continue
            m = re.match(r"virtual (.+?) ?(\w+)\((.*)\) = 0;$", line)
            if not m:
                raise SystemExit(f"unread line in {family} {version}: {line}")
            ret, name, params = m.groups()
            methods.append((name, " ".join(ret.split()), params.strip()))
        versions.append((family, version, methods))
    return versions


def return_kind(ret: str):
    ret = re.sub(r"/\*.*?\*/", "", ret).strip()
    if ret == "const char *":
        return "K_STR", 0
    if ret in FLOATS:
        return "K_FLOAT", 0
    if ret in REGISTER_STRUCTS:
        return "K_REG_STRUCT", REGISTER_STRUCTS[ret]
    if ret in MEMORY_STRUCTS:
        return "K_MEM", MEMORY_STRUCTS[ret]
    if ret.endswith("*") or ret in SCALARS:
        return "K_ZERO", 0
    raise SystemExit(f"unknown return type: {ret}")


def c_return_type(t: str) -> str:
    t = re.sub(r"/\*.*?\*/", "", t).strip()
    t = " ".join(t.split())
    if t in ("CSteamID", "CGameID"):
        return "md_steam_id"
    return c_type(t)


def c_type(t: str) -> str:
    t = re.sub(r"/\*.*?\*/", "", t).strip()
    t = " ".join(t.split())
    if t in SCALARS:
        return t
    if t in ("CSteamID", "CGameID"):
        return "uint64_t"
    if t in ("CGameID &", "CGameID&"):
        return "uint64_t *"
    if t == "const char *" or t == "char *":
        return t
    if "(*" in t:
        return "void *"
    if t.endswith("*"):
        base = t[:-1].strip()
        if base in SCALARS:
            return t
        if base.startswith("const "):
            inner = base[6:].strip()
            if inner in SCALARS:
                return t
            return "const void *"
        return "void *"
    raise SystemExit(f"no C type for parameter: {t}")


def split_params(params: str):
    out, depth, current = [], 0, ""
    for ch in params:
        if ch == "(":
            depth += 1
        elif ch == ")":
            depth -= 1
        if ch == "," and depth == 0:
            out.append(current.strip())
            current = ""
        else:
            current += ch
    if current.strip():
        out.append(current.strip())
    return out


def version_number(version: str) -> int:
    digits = re.findall(r"\d+", version)
    return int(digits[-1]) if digits else 0


def main():
    header = Path(sys.argv[1]).read_text()
    out = Path(sys.argv[2])
    versions = parse(header)
    # (family, method, C function) -> the interface version whose signature the function takes, or None for the
    # newest version that has the method. A fourth column names an older version when the method changed types.
    implemented = {}
    for line in (out / "implemented.txt").read_text().splitlines():
        line = line.split("#")[0].strip()
        if line:
            family, method, cname, *since = line.split()
            implemented[(family, method, cname)] = since[0] if since else None

    signature = {}
    for family, version, methods in sorted(versions, key=lambda v: version_number(v[1])):
        for name, ret, params in methods:
            for (f, m, cname), wanted in implemented.items():
                if (f, m) == (family, name) and wanted in (None, version):
                    signature[(f, m, cname)] = (ret, params)
    missing = [k for k in implemented if k not in signature]
    if missing:
        raise SystemExit(f"served methods no interface has: {missing}")

    slots = max(len(m) for _, _, m in versions)
    h = ["/* Generated by SteamClient/tools/gen_interfaces.py; do not edit. */", "#pragma once",
         "#include <stdint.h>", '#include "stubs.h"', "", f"#define MD_MAX_SLOTS {slots}", ""]
    declared = {}
    for (family, name, cname) in sorted(implemented, key=lambda k: k[2]):
        ret, params = signature[(family, name, cname)]
        args = ["void *self"] + [f"{c_type(p)} a{i}" for i, p in enumerate(split_params(params))]
        line = f"{c_return_type(ret) if ret != 'void' else 'void'} {cname}({', '.join(args)});"
        if declared.setdefault(cname, line) != line:
            raise SystemExit(f"{cname} serves methods of different signatures")
    h += sorted(set(declared.values()))
    h.append("")
    for slot in range(slots):
        h.append(f"void md_stub_{slot}(void);")
        h.append(f"void md_stub_mem_{slot}(void);")
    h.append("#ifdef __i386__")
    for slot in range(slots):
        h.append(f"void md_stub_flt_{slot}(void);")
    h.append("#endif")
    c = ["/* Generated by SteamClient/tools/gen_interfaces.py; do not edit. */",
         '#include "generated.h"', '#include "stubs.h"', ""]
    # One entry per slot: the slot number goes to the common stub, which finds the interface through `this`.
    asm = ["#ifdef __i386__", "#define MD_REG_STUB(n) md_stub_mem_##n", "#define MD_FLT_STUB(n) md_stub_flt_##n",
           '__asm__(".text\\n"']
    for slot in range(slots):
        for prefix, common in (("md_stub_", "md_stub_common"), ("md_stub_mem_", "md_stub_common_mem"),
                               ("md_stub_flt_", "md_stub_common_flt")):
            asm.append(f'    ".globl {prefix}{slot}\\n.hidden {prefix}{slot}\\n.type {prefix}{slot},@function\\n'
                       f'{prefix}{slot}:\\n mov ${slot}, %ecx\\n jmp {common}\\n"')
    asm += [");", "#else", "#define MD_REG_STUB(n) md_stub_##n", "#define MD_FLT_STUB(n) md_stub_##n",
            '__asm__(".text\\n"']
    for slot in range(slots):
        for prefix, reg, common in (("md_stub_", "esi", "md_stub_common"), ("md_stub_mem_", "edx", "md_stub_common_mem")):
            asm.append(f'    ".globl {prefix}{slot}\\n.hidden {prefix}{slot}\\n.type {prefix}{slot},@function\\n'
                       f'{prefix}{slot}:\\n mov ${slot}, %{reg}\\n jmp {common}\\n"')
    asm += [");", "#endif"]
    c += asm + [""]
    bound = set()
    entries = []
    for family, version, methods in versions:
        ident = re.sub(r"\W", "_", version)
        kinds, table = [], []
        for slot, (name, ret, params) in enumerate(methods):
            kind, size = return_kind(ret)
            kinds.append(f"{{{kind}, {size}}}")
            served = [k for k in implemented if k[:2] == (family, name) and signature[k] == (ret, params)]
            if served:
                table.append(f"(void *){served[0][2]}")
                bound.add(served[0])
            elif kind == "K_MEM":
                table.append(f"(void *)md_stub_mem_{slot}")
            elif kind == "K_REG_STRUCT":
                table.append(f"(void *)MD_REG_STUB({slot})")
            elif kind == "K_FLOAT":
                table.append(f"(void *)MD_FLT_STUB({slot})")
            else:
                table.append(f"(void *)md_stub_{slot}")
        c.append(f"static const struct md_return kinds_{ident}[] = {{{', '.join(kinds)}}};")
        c.append(f"static void *const vtable_{ident}[] = {{{', '.join(table)}}};")
        c.append(f'static const struct md_version info_{ident} = {{"{family}", "{version}", {len(methods)}, '
                 f"kinds_{ident}}};")
        c.append(f"static const struct md_interface object_{ident} = {{vtable_{ident}, &info_{ident}}};")
        entries.append(f'    {{"{version}", &object_{ident}}},')
    c += ["", "const struct md_interface_entry md_interfaces[] = {"] + entries + ["    {0, 0},", "};", ""]
    unused = [k for k in implemented if k not in bound]
    if unused:
        raise SystemExit(f"served methods bound to no version: {unused}")
    (out / "generated.h").write_text("\n".join(h) + "\n")
    (out / "generated.c").write_text("\n".join(c))
    print(f"{len(versions)} interface versions, {sum(len(m) for _, _, m in versions)} slots, "
          f"{len(implemented)} served methods, up to {slots} slots")


if __name__ == "__main__":
    main()
