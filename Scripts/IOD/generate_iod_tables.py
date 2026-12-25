#!/usr/bin/env python3
"""Generate the IOD and module tables of every storage SOP Class from PS3.3 and PS3.4.

    python3 Scripts/IOD/generate_iod_tables.py --part03 part03.xml --part04 part04.xml

Reads the DocBook of one edition and writes Sources/DicomData/Resources/DicomIODTable.json:

- sopClasses: the IOD section of each SOP Class, from the "IOD Specification" column of the
  PS3.4 tables that list a SOP Class UID (Standard and Media Storage SOP Classes);
- iods: the module table of each of those IODs, as printed: IE, module name, the section the
  module is defined in, usage (M, C or U) and the attribute table of that section;
- tables: the attribute tables those modules reach, including the macros they include. An
  attribute is "tag/depth/type" with the Type as printed (1, 1C, 2, 2C, 3); an inclusion is
  "@table/depth", followed by "/c" when the row states a condition.

Conditions are not transcribed: the consumer treats conditional modules, conditional inclusions
and Types 1C and 2C as not evaluated. Functional Group Macro tables are not part of the output.

The DocBook files are not kept in the repository; manifest.json records their SHA-256 and the
SHA-256 of the output. A run with other inputs fails unless --accept-inputs is given, which
rewrites the manifest. --check fails when the resource is not what the inputs generate. No
network is used and the output is deterministic.

The table layout reading (cells spanning rows, nesting marks, module references by section) is
ported from DcmSwift's Scripts/generate-dicom-iods.py:

    MIT License. Copyright (c) 2019-2026 OPALE, https://www.opale.fr
    (full text in ThirdPartyLicenses/DcmSwift/LICENSE)
"""

import argparse
import hashlib
import json
from pathlib import Path
import re
import xml.etree.ElementTree as ET

DB = "{http://docbook.org/ns/docbook}"
XML_ID = "{http://www.w3.org/XML/1998/namespace}id"
INVISIBLE = dict.fromkeys(map(ord, "​‌‍⁠﻿"), None)
TAG = re.compile(r"^\(([0-9A-Fa-f]{4}),([0-9A-Fa-f]{4})\)$")
TYPES = {"1", "1C", "2", "2C", "3"}
HERE = Path(__file__).resolve().parent
PACKAGE = HERE.parent.parent
MANIFEST = HERE / "manifest.json"
OUTPUT = PACKAGE / "Sources/DicomData/Resources/DicomIODTable.json"


def text(element):
    if element is None:
        return ""
    return re.sub(r"\s+", " ", "".join(element.itertext()).translate(INVISIBLE)).strip()


def cells_of(row):
    return [cell for cell in row if cell.tag in (DB + "td", DB + "th")]


def header_of(table):
    head = table.find(DB + "thead")
    first = head.find(DB + "tr") if head is not None else None
    return [text(cell) for cell in cells_of(first)] if first is not None else []


def laid_out(table):
    """Body rows with one cell per column; a cell spanning rows or columns fills each of them."""
    body = table.find(DB + "tbody")
    result = []
    pending = {}
    for row in ([] if body is None else body.findall(DB + "tr")):
        cells = []

        def fill():
            while len(cells) in pending:
                cell, remaining = pending[len(cells)]
                if remaining <= 1:
                    del pending[len(cells)]
                else:
                    pending[len(cells)] = (cell, remaining - 1)
                cells.append(cell)

        for cell in cells_of(row):
            fill()
            down = int(cell.get("rowspan") or 1)
            for _ in range(int(cell.get("colspan") or 1)):
                if down > 1:
                    pending[len(cells)] = (cell, down - 1)
                cells.append(cell)
        fill()
        result.append((row, cells))
    return result


def column(header, name):
    return next((index for index, title in enumerate(header) if title.startswith(name)), None)


def links(element):
    return [node.get("linkend") or node.get("targetptr") or ""
            for node in element.iter() if node.tag in (DB + "xref", DB + "olink")]


def identifier(element, prefix):
    value = element.get(XML_ID) or ""
    return value[len(prefix):] if value.startswith(prefix) else ""


def edition(root, part):
    found = re.search(rf"{part} (20\d\d[a-z])", text(root.find(DB + "subtitle")))
    if not found:
        raise SystemExit(f"{part} edition not found")
    return found.group(1)


def is_attribute_table(header):
    return None not in (column(header, "Attribute Name"), column(header, "Tag"), column(header, "Type"))


def attribute_table(table):
    header = header_of(table)
    tag, kind = column(header, "Tag"), column(header, "Type")
    entries = []
    for row, cells in laid_out(table):
        own = cells_of(row)
        first = text(own[0]) if own else ""
        depth = len(first) - len(first.lstrip(">"))
        # The nesting marks may fill a cell of their own before "Include".
        if first and not first.strip(">").strip() and len(own) > 1 and text(own[1]).startswith("Include"):
            own = own[1:]
            first = ">" * depth + text(own[0])
        if first.lstrip(">").lstrip().startswith("Include"):
            targets = [link[len("table_"):] for link in links(own[0]) if link.startswith("table_")]
            if targets:
                # What follows the reference may state a condition, as in "Include Table C.18.1-1 if and
                # only if Value Type (0040,A040) is NUM".
                conditional = re.search(r"\b(if|when|unless)\b", first, re.IGNORECASE) is not None
                entries.append(f"@{targets[0]}/{depth}" + ("/c" if conditional else ""))
            continue
        if len(cells) <= max(tag, kind) or cells[tag] is None:
            continue
        match = TAG.match(text(cells[tag]).replace(" ", ""))
        requirement = text(cells[kind])
        if match and requirement in TYPES:
            entries.append(f"{(match.group(1) + match.group(2)).upper()}/{depth}/{requirement}")
    return {"name": text(table.find(DB + "caption")), "entries": entries}


def module_tables(root):
    """The attribute table of each section that defines a module: the first one of the section."""
    result = {}
    for section in root.iter(DB + "section"):
        for table in section.iter(DB + "table"):
            if is_attribute_table(header_of(table)):
                result[identifier(section, "sect_")] = identifier(table, "table_")
                break
    return result


def iod_tables(root, sections):
    """IOD module tables, keyed by the section that contains them directly."""
    parents = {child: parent for parent in root.iter() for child in parent}
    iods = {}
    for table in root.iter(DB + "table"):
        header = header_of(table)
        module, usage, reference = column(header, "Module"), column(header, "Usage"), column(header, "Reference")
        if header[0:1] != ["IE"] or None in (module, usage, reference):
            continue
        section = parents.get(table)
        while section is not None and section.tag != DB + "section":
            section = parents.get(section)
        key = identifier(section, "sect_") if section is not None else ""
        if not key.startswith("A."):
            continue
        modules = []
        for _, cells in laid_out(table):
            if len(cells) <= max(module, usage, reference):
                continue
            targets = [link[len("sect_"):] for link in links(cells[reference]) if link.startswith("sect_")]
            use = text(cells[usage])[:1]
            if not targets or use not in ("M", "C", "U"):
                raise SystemExit(f"Unexpected module row in {key}: {text(cells[module])}")
            entry = {"ie": text(cells[0]), "name": text(cells[module]), "section": targets[0], "usage": use}
            if targets[0] in sections:
                entry["table"] = sections[targets[0]]
            modules.append(entry)
        if modules:
            if key in iods:
                raise SystemExit(f"Two module tables in {key}")
            iods[key] = {"name": text(section.find(DB + "title")), "modules": modules}
    return iods


def sop_classes(root):
    result = {}
    for table in root.iter(DB + "table"):
        header = header_of(table)
        uid, specification = column(header, "SOP Class UID"), column(header, "IOD Specification")
        if uid is None or specification is None:
            continue
        for _, cells in laid_out(table):
            if len(cells) <= max(uid, specification):
                continue
            value = re.sub(r"\s", "", text(cells[uid]))
            targets = [link[len("sect_"):] for link in links(cells[specification]) if link.startswith("sect_")]
            if re.fullmatch(r"[0-9.]+", value) and targets:
                result[value] = targets[0]
    return result


def generate(part03, part04):
    root3, root4 = ET.parse(part03).getroot(), ET.parse(part04).getroot()
    found = edition(root3, "PS3.3")
    if edition(root4, "PS3.4") != found:
        raise SystemExit("PS3.3 and PS3.4 are of different editions")
    iods = iod_tables(root3, module_tables(root3))
    # A SOP Class references the IOD section; its module table may be in a subsection (A.3 and A.3.3).
    resolved = {}
    for uid, section in sop_classes(root4).items():
        if not section.startswith("A."):
            continue  # Media Storage Directory (F.3) is a directory of records, not a composite IOD.
        candidates = sorted(key for key in iods if key == section or key.startswith(section + "."))
        if len(candidates) != 1:
            raise SystemExit(f"SOP Class {uid}: {len(candidates)} module tables under {section}")
        resolved[uid] = candidates[0]
    used = {key: iods[key] for key in sorted(set(resolved.values()))}
    by_id = {identifier(table, "table_"): table for table in root3.iter(DB + "table")}
    tables = {}
    pending = sorted({module["table"] for iod in used.values() for module in iod["modules"] if "table" in module})
    while pending:
        key = pending.pop()
        if key in tables:
            continue
        if key not in by_id or not is_attribute_table(header_of(by_id[key])):
            tables[key] = None  # An inclusion of something other than an attribute table.
            continue
        tables[key] = attribute_table(by_id[key])
        pending += [entry[1:].split("/")[0] for entry in tables[key]["entries"] if entry.startswith("@")]
    return {
        "schemaVersion": 1,
        "edition": found,
        "sopClasses": dict(sorted(resolved.items())),
        "iods": used,
        "tables": {key: value for key, value in sorted(tables.items()) if value is not None},
    }


def sha256(path):
    return hashlib.sha256(Path(path).read_bytes()).hexdigest()


def main():
    parser = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    parser.add_argument("--part03", type=Path, required=True)
    parser.add_argument("--part04", type=Path, required=True)
    parser.add_argument("--accept-inputs", action="store_true", help="Record these inputs in manifest.json")
    parser.add_argument("--check", action="store_true", help="Fail if the resource differs instead of writing it")
    arguments = parser.parse_args()
    manifest = json.loads(MANIFEST.read_text()) if MANIFEST.exists() else {}
    inputs = [{"file": "part03.xml", "sha256": sha256(arguments.part03)},
              {"file": "part04.xml", "sha256": sha256(arguments.part04)}]
    recorded = [{"file": item["file"], "sha256": item["sha256"]} for item in manifest.get("docbook", [])]
    if inputs != recorded and not arguments.accept_inputs:
        raise SystemExit("The inputs are not the ones recorded in manifest.json (--accept-inputs records them)")
    table = generate(arguments.part03, arguments.part04)
    encoded = (json.dumps(table, ensure_ascii=False, separators=(",", ":"), sort_keys=True) + "\n").encode()
    digest = hashlib.sha256(encoded).hexdigest()
    if arguments.check:
        if OUTPUT.read_bytes() != encoded or manifest.get("output", {}).get("sha256") != digest:
            raise SystemExit(f"{OUTPUT} is not up to date")
        return
    OUTPUT.write_bytes(encoded)
    MANIFEST.write_text(json.dumps({
        "schemaVersion": 1,
        "dicomEdition": table["edition"],
        "generator": "Scripts/IOD/generate_iod_tables.py",
        "docbook": [{**item, "edition": f"PS3.{item['file'][5]} {table['edition']}"} for item in inputs],
        "output": {"path": str(OUTPUT.relative_to(PACKAGE)), "sha256": digest},
    }, indent=2) + "\n")
    print(f"{len(table['sopClasses'])} SOP Classes, {len(table['iods'])} IODs, {len(table['tables'])} attribute tables")


if __name__ == "__main__":
    main()
