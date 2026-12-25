#!/usr/bin/env python3
"""Generate the PS3.16 context groups and the Body Part Examined table (Table L-1).

Reads the DocBook of PS3.16 (part16.xml) of the edition manifest.json declares as
dicomEdition, the one the data dictionary uses, and writes
Sources/DicomData/Generated/DicomTerminologyTables.swift: every context group
(Annex B) with its keyword, name, extensibility, UID, codes and included groups,
and every row of Table L-1 that gives a Body Part Examined value.

The DocBook is not kept in the repository and no network is used; manifest.json
records its SHA-256 (terminology.docbook), a part16.xml with another digest is
refused, and the generated file repeats the digest. For a new edition, set
dicomEdition and that digest in manifest.json first. Use --check for a read-only
reproducibility gate against the same file.

    python3 generate_terminology.py --part16 part16.xml
    python3 generate_terminology.py --part16 part16.xml --check

The table layout (cells spanning rows and columns) and the reading of the context
group sections are ported from DcmSwift's Scripts/generate-dicom-terminology.py and
generate-dicom-body-parts.py, MIT License, Copyright (c) 2019-2026 OPALE,
https://www.opale.fr.
"""

import argparse
import hashlib
import json
from pathlib import Path
import re
import xml.etree.ElementTree as ET


ROOT = Path(__file__).resolve().parents[2]
MANIFEST = Path(__file__).with_name("manifest.json")
SWIFT_TABLE = ROOT / "Sources/DicomData/Generated/DicomTerminologyTables.swift"
DB = "{http://docbook.org/ns/docbook}"
XML_ID = "{http://www.w3.org/XML/1998/namespace}id"
INVISIBLE = dict.fromkeys(map(ord, "​‌‍⁠﻿"), None)
CID_SECTION = re.compile(r"^sect_CID_(\d+)$")
EDITION = re.compile(r"DICOM PS3\.16 (\d{4}[a-e])")


def text(element):
    return re.sub(r"\s+", " ", "".join(element.itertext()).translate(INVISIBLE)).strip()


def rows(table):
    """The header cells, and each body row with its cells laid out on the table's columns: a cell
    spanning several rows or columns fills each of them, as in an HTML table."""
    header = []
    head = table.find(f".//{DB}thead")
    if head is not None:
        first = head.find(f"{DB}tr")
        if first is not None:
            header = [text(cell) for cell in first if cell.tag in (f"{DB}th", f"{DB}td")]
    body = table.find(f".//{DB}tbody")
    laid_out = []
    pending = {}  # column -> (text, rows still covered)
    for row in ([] if body is None else body.iter(f"{DB}tr")):
        cells = []
        column_index = 0
        for cell in list(row) + [None]:
            if cell is not None and cell.tag not in (f"{DB}td", f"{DB}th"):
                continue
            while column_index in pending:
                value, remaining = pending[column_index]
                cells.append(value)
                if remaining <= 1:
                    del pending[column_index]
                else:
                    pending[column_index] = (value, remaining - 1)
                column_index += 1
            if cell is None:
                break
            value = text(cell)
            down = int(cell.get("rowspan", "1") or 1)
            for _ in range(int(cell.get("colspan", "1") or 1)):
                cells.append(value)
                if down > 1:
                    pending[column_index] = (value, down - 1)
                column_index += 1
        laid_out.append((row, cells))
    return header, laid_out


def column(header, name):
    for index, title in enumerate(header):
        if title.startswith(name):
            return index
    return None


def context_groups(root):
    groups = []
    for section in root.iter(f"{DB}section"):
        match = CID_SECTION.match(section.get(XML_ID) or "")
        if not match:
            continue
        title = section.find(f"{DB}title")
        name = re.sub(r"^CID \d+ ", "", text(title)) if title is not None else ""
        group = {"cid": int(match.group(1)), "name": name,
                 "keyword": "", "extensible": True, "uid": ""}
        # The metadata list: Keyword, Type, Version, UID.
        metadata = section.find(f"{DB}variablelist")
        if metadata is not None:
            for entry in metadata.iter(f"{DB}varlistentry"):
                term, item = entry.find(f"{DB}term"), entry.find(f"{DB}listitem")
                if term is None or item is None:
                    continue
                key = text(term)
                if key == "Type:":
                    group["extensible"] = text(item).lower() == "extensible"
                elif key == "Keyword:":
                    group["keyword"] = text(item)
                elif key == "UID:":
                    group["uid"] = re.sub(r"\s", "", text(item))
        codes, includes = [], []
        for table in section.iter(f"{DB}table"):
            header, body = rows(table)
            scheme, value, meaning = (column(header, key) for key in
                                      ("Coding Scheme Designator", "Code Value", "Code Meaning"))
            version = column(header, "Coding Scheme Version")
            for row, cells in body:
                links = [CID_SECTION.match(x.get("linkend") or "") for x in row.iter(f"{DB}xref")]
                own = [cell for cell in row if cell.tag in (f"{DB}td", f"{DB}th")]
                # "Include CID n" spans the code columns; other cells, such as notes, stay empty.
                if own and text(own[0]).startswith("Include") and not any(text(cell) for cell in own[1:]):
                    includes += [int(link.group(1)) for link in links if link]
                    continue
                if None in (scheme, value, meaning) or len(cells) <= max(scheme, value, meaning):
                    continue
                if cells[value]:
                    has_version = version is not None and version < len(cells)
                    codes.append((cells[scheme], cells[value], cells[meaning], cells[version] if has_version else ""))
        group["codes"], group["includes"] = codes, includes
        groups.append(group)
    return sorted(groups, key=lambda group: group["cid"])


def body_parts(root):
    table = next((element for element in root.iter(f"{DB}table") if element.get("label") == "L-1"), None)
    if table is None:
        raise SystemExit("Table L-1 not found")
    entries = {}
    for row in table.iter(f"{DB}tr"):
        cells = [text(cell) for cell in row]
        if len(cells) >= 4 and cells[0] in ("SCT", "DCM") and cells[3]:
            entries[cells[3]] = (cells[0], cells[1], cells[2])
    return sorted(entries.items())


def field(value):
    if "\t" in value or "\n" in value or '"""#' in value:
        raise SystemExit("Unsupported character in terminology text: " + value)
    return value


def swift_table(edition, digest, groups, parts):
    lines = [
        "//",
        "//  DicomTerminologyTables.swift",
        "//  DicomData",
        "//",
        "//  Contains the generated PS3.16 context groups and the Body Part Examined table (Table L-1).",
        "//",
        "",
        "// Generated by Scripts/Dictionary/generate_terminology.py from the DocBook of PS3.16. Do not edit.",
        "// The tables are string literals decoded once by `DicomTerminology`, as the data dictionary is (#3094).",
        "",
        "enum DicomTerminologyTables {",
        f'    static let edition = "{field(edition)}"',
        "    /// SHA-256 of the part16.xml the tables were read from.",
        f'    static let sourceSHA256 = "{digest}"',
        f"    static let contextGroupCount = {len(groups)}",
        f"    static let bodyPartCount = {len(parts)}",
        "",
        "    /// A group line `@`, CID, keyword, name, E (extensible) or N, UID and included CIDs separated by commas,",
        "    /// followed by its code lines: scheme, value, meaning and Coding Scheme Version. Fields are separated by tabs.",
        '    static let encodedContextGroups = #"""',
    ]
    for group in groups:
        lines.append("\t".join(["@", str(group["cid"]), field(group["keyword"]), field(group["name"]),
                                "E" if group["extensible"] else "N", field(group["uid"]),
                                ",".join(str(cid) for cid in group["includes"])]).rstrip("\t"))
        lines.extend("\t".join(field(part) for part in code).rstrip("\t") for code in group["codes"])
    lines.extend(['"""#', "",
                  "    /// One row of Table L-1 per line: Body Part Examined, scheme, value and meaning, separated by tabs.",
                  '    static let encodedBodyParts = #"""'])
    lines.extend("\t".join([field(term)] + [field(part) for part in code]) for term, code in parts)
    lines.extend(['"""#', "}", ""])
    return "\n".join(lines).encode()


def generate(part16):
    data = part16.read_bytes()
    digest = hashlib.sha256(data).hexdigest()
    manifest = json.loads(MANIFEST.read_text())
    if digest != manifest["terminology"]["docbook"]["sha256"]:
        raise SystemExit(f"part16.xml has SHA-256 {digest}; manifest.json declares another")
    root = ET.fromstring(data)
    declared = manifest["dicomEdition"]
    found = next((match.group(1) for element in root.iter() if element.tag in (f"{DB}subtitle", f"{DB}title")
                  if (match := EDITION.search(text(element)))), None)
    if found != declared:
        raise SystemExit(f"part16.xml is edition {found}; the dictionary uses {declared}")
    groups, parts = context_groups(root), body_parts(root)
    if not groups or not parts:
        raise SystemExit("No context group or no Table L-1 row was read")
    return swift_table(declared, digest, groups, parts), len(groups), len(parts)


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--part16", type=Path, required=True, help="Path to part16.xml of the dictionary's edition")
    parser.add_argument("--check", action="store_true", help="Fail if the generated file differs instead of writing it")
    arguments = parser.parse_args()
    encoded, group_count, part_count = generate(arguments.part16)
    if arguments.check:
        if not SWIFT_TABLE.exists() or SWIFT_TABLE.read_bytes() != encoded:
            raise SystemExit(f"{SWIFT_TABLE} is not up to date")
    else:
        SWIFT_TABLE.write_bytes(encoded)
    print(f"{group_count} context groups, {part_count} body parts")


if __name__ == "__main__":
    main()
