#!/usr/bin/env python3
"""Write the supplement that brings the pinned dictionary snapshot to a newer edition.

Reads the registries of PS3.6 (Tables 6-1, 7-1, 8-1 and 9-1) and the command
fields of PS3.7 (Tables E.1-1 and E.2-1) from the DocBook of one edition, compares
them with the pinned snapshot and writes Sources/supplement.json: every element the
snapshot lacks, and every element the edition changed (marked "amends"). The
snapshot plus the supplement then equal the registries of that edition.

The DocBook files are not kept in the repository; manifest.json records their
SHA-256. No network is used. After a run, set dicomEdition and the digests in
manifest.json, run generate_dictionary.py and review the output diffs.
"""

import argparse
import ast
import hashlib
import json
from pathlib import Path
import re
import xml.etree.ElementTree as ET


DOCBOOK = "{http://docbook.org/ns/docbook}"
SOURCES = Path(__file__).with_name("Sources")
PART06_TABLES = ["Registry of DICOM Data Elements", "Registry of DICOM File Meta Elements",
                 "Registry of DICOM Directory Structuring Elements", "Registry of DICOM Dynamic RTP Payload Elements"]
PART07_TABLES = ["Command Fields", "Retired Command Fields"]


def rows(root, caption):
    for table in root.iter(DOCBOOK + "table"):
        found = table.find(DOCBOOK + "caption")
        if found is not None and "".join(found.itertext()).strip() == caption:
            return [["".join(cell.itertext()).replace("​", "").strip() for cell in row.findall(DOCBOOK + "td")]
                    for row in table.find(DOCBOOK + "tbody").findall(DOCBOOK + "tr")]
    raise SystemExit(f"Table '{caption}' not found")


def edition(root, part):
    found = re.search(rf"{part} (20\d\d[a-z])", "".join(root.find(DOCBOOK + "subtitle").itertext()))
    if not found:
        raise SystemExit(f"{part} edition not found")
    return found.group(1)


def registries(part06, part07):
    """Every definition of the edition, keyed as the generator keys them, in the conventions of the snapshot."""
    definitions = {}
    sources = [(part06, caption, "PS3.6") for caption in PART06_TABLES] + [(part07, caption, "PS3.7") for caption in PART07_TABLES]
    for root, caption, part in sources:
        for cells in rows(root, caption):
            tag, name, keyword, vr, vm = cells[:5]
            # The last column of PS3.6 marks retirement ("RET"); Table E.2-1 of PS3.7 lists retired fields only.
            retired = caption == "Retired Command Fields" or (part == "PS3.6" and cells[5].startswith("RET"))
            key = tag.strip("()").replace(",", "").upper()
            if len(key) != 8:
                raise SystemExit("Unexpected tag: " + tag)
            if vr.startswith("See Note"):
                continue  # Item and delimiter tags have no VR; the parser handles them structurally.
            if key in definitions:
                raise SystemExit("Duplicate definition: " + key)
            definitions[key] = {
                # A retired entry the Standard lists by tag only has no VR and keeps its place as OB.
                "vrs": vr.split(" or ") if vr else ["OB"],
                # "1-n or 1" (a LUT read as one OW value) is kept as its general form.
                "vm": vm.split(" or ")[0] or "1",
                "name": name.replace("µ", "u") or "Retired-blank",
                "keyword": keyword,
                "retired": retired,
                "part": part,
            }
    return definitions


def snapshot():
    tables = {}
    for node in ast.parse((SOURCES / "dictionary.py").read_text()).body:
        if isinstance(node, ast.AnnAssign) and node.target.id in {"DicomDictionary", "RepeatersDictionary"}:
            tables[node.target.id] = ast.literal_eval(node.value)
    definitions = {}
    for table in tables.values():
        for tag, (vr, vm, name, retired, keyword) in table.items():
            if vr != "NONE":
                definitions[f"{tag:08X}" if isinstance(tag, int) else tag.upper()] = {
                    "vrs": vr.split(" or "), "vm": vm, "name": name, "keyword": keyword, "retired": bool(retired)}
    return definitions


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--part06", type=Path, required=True)
    parser.add_argument("--part07", type=Path, required=True)
    args = parser.parse_args()
    part06, part07 = ET.parse(args.part06).getroot(), ET.parse(args.part07).getroot()
    version = edition(part06, "PS3.6")
    if edition(part07, "PS3.7") != version:
        raise SystemExit("PS3.6 and PS3.7 are of different editions")
    current, pinned = registries(part06, part07), snapshot()
    if pinned.keys() - current.keys():
        raise SystemExit("The edition no longer lists: " + ", ".join(sorted(pinned.keys() - current.keys())))
    entries = []
    for key, definition in sorted(current.items()):
        part = definition.pop("part")
        if pinned.get(key) == definition:
            continue
        if "X" in key or part != "PS3.6":
            raise SystemExit("The supplement holds concrete PS3.6 tags only: " + key)
        entry = {"tag": key, **definition, "source": f"PS3.6 {version}"}
        if key in pinned:
            entry["amends"] = True
        entries.append(entry)
    output = SOURCES / "supplement.json"
    output.write_text(json.dumps(entries, indent=2, ensure_ascii=False) + "\n")
    for path in [args.part06, args.part07, output]:
        print(hashlib.sha256(path.read_bytes()).hexdigest(), path.name)
    amended = sum(1 for entry in entries if entry.get("amends"))
    print(f"Edition {version}: {len(current)} definitions, {len(entries) - amended} added and {amended} amended over the snapshot")
