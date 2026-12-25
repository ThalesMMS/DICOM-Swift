#!/usr/bin/env python3
"""Whole-file differential against pydicom through the DICOM JSON model (issue #3400).

Every DICOM file pydicom ships as test data is converted to DICOM JSON twice: by
`dicomtool convert --to json` and by pydicom's `Dataset.to_json_dict()`. The two objects are
compared element by element, sequences included, and every divergence is listed. A divergence
is either covered by an entry of `pydicom_json_differential_exceptions.json` (a difference by
design with its justification, or a known defect pending its issue) or it fails the run.

Run it with an interpreter that has pydicom installed (nothing is installed or downloaded here):

    <python-with-pydicom> Scripts/conformance/pydicom_json_differential.py \
        --dicomtool .build/debug/dicomtool [--report report.json] [--corpus DIR ...]

`run_pydicom_json_differential.sh` builds dicomtool and takes the interpreter from
`DICOM_DIFFERENTIAL_PYTHON`.

Exit status: 0 when every divergence is covered, 1 when one is not or an exception entry no
longer matches anything, 2 when the oracle or dicomtool is unavailable.
"""

from __future__ import annotations

import argparse
import fnmatch
import json
import math
import subprocess
import sys
import tempfile
from pathlib import Path

SKIPPED_SUFFIXES = {".json", ".txt", ".dump", ".icc", ".gz", ".py", ".pyc", ".md", ".zip"}
SKIPPED_NAMES = {"README"}
NUMERIC_STRING_VRS = {"DS", "IS", "SV", "UV"}
FLOAT_VRS = {"FL", "FD", "DS"}
TEXT_PREVIEW = 96


def corpus_files(roots: list[Path]) -> list[tuple[Path, Path]]:
    files = []
    for root in roots:
        for path in sorted(root.rglob("*")):
            if (path.is_file() and path.suffix.lower() not in SKIPPED_SUFFIXES and path.name not in SKIPPED_NAMES
                    and "__pycache__" not in path.parts):
                files.append((root, path))
    return files


def preview(value) -> str:
    text = json.dumps(value, ensure_ascii=False, sort_keys=True)
    return text if len(text) <= TEXT_PREVIEW else f"{text[:TEXT_PREVIEW]}… ({len(text)} characters)"


def numbers_agree(left, right, vr: str) -> bool:
    """One number written two ways ("1.50" and 1.5; 1 and 1.0) is one value."""
    try:
        a, b = float(left), float(right)
    except (TypeError, ValueError):
        return False
    if math.isnan(a) and math.isnan(b):
        return True
    if vr == "FL":
        return math.isclose(a, b, rel_tol=1e-6, abs_tol=1e-37)
    return a == b


def values_agree(left, right, vr: str) -> bool:
    if left == right:
        return True
    if isinstance(left, dict) and isinstance(right, dict):
        return False
    if vr in NUMERIC_STRING_VRS | FLOAT_VRS and not isinstance(left, (dict, list)) and not isinstance(right, (dict, list)):
        return left is not None and right is not None and numbers_agree(left, right, vr)
    return False


def compare(oracle: dict, own: dict, path: str, out: list[dict]) -> None:
    """Appends one record per divergent element; `oracle` is pydicom's object, `own` is dicomtool's."""
    for tag in sorted(set(oracle) | set(own)):
        where = f"{path}{tag}"
        if tag not in own:
            out.append({"kind": "missing-in-dicomtool", "path": where, "tag": tag, "vr": oracle[tag].get("vr", ""),
                        "pydicom": preview(oracle[tag]), "dicomtool": None})
            continue
        if tag not in oracle:
            out.append({"kind": "extra-in-dicomtool", "path": where, "tag": tag, "vr": own[tag].get("vr", ""),
                        "pydicom": None, "dicomtool": preview(own[tag])})
            continue
        a, b = oracle[tag], own[tag]
        vr = a.get("vr", "")
        if vr != b.get("vr", ""):
            out.append({"kind": "vr-mismatch", "path": where, "tag": tag, "vr": vr, "dicomtool_vr": b.get("vr", ""),
                        "pydicom": preview(a), "dicomtool": preview(b)})
            continue
        a_keys = sorted(k for k in a if k != "vr")
        b_keys = sorted(k for k in b if k != "vr")
        if a_keys != b_keys:
            out.append({"kind": "representation-mismatch", "path": where, "tag": tag, "vr": vr,
                        "pydicom": preview(a), "dicomtool": preview(b)})
            continue
        if "Value" not in a:
            if a != b:
                out.append({"kind": "value-mismatch", "path": where, "tag": tag, "vr": vr,
                            "pydicom": preview(a), "dicomtool": preview(b)})
            continue
        left, right = a["Value"], b["Value"]
        if len(left) != len(right):
            out.append({"kind": "value-count-mismatch", "path": where, "tag": tag, "vr": vr,
                        "pydicom": preview(left), "dicomtool": preview(right)})
            continue
        if vr == "SQ":
            for index, (item_a, item_b) in enumerate(zip(left, right)):
                compare(item_a, item_b, f"{where}[{index}].", out)
            continue
        differing = [(x, y) for x, y in zip(left, right) if not values_agree(x, y, vr)]
        if differing:
            # Two differences of notation get a kind of their own: "" against null, and space padding.
            if all(x == "" and y is None for x, y in differing):
                kind = "empty-value-notation"
            elif all(isinstance(x, str) and isinstance(y, str) and x.strip(" ") == y.strip(" ") for x, y in differing):
                kind = "padding-mismatch"
            else:
                kind = "value-mismatch"
            out.append({"kind": kind, "path": where, "tag": tag, "vr": vr,
                        "pydicom": preview(left), "dicomtool": preview(right)})


def oracle_json(path: Path):
    import pydicom

    dataset = pydicom.dcmread(path, force=True)
    return dataset.to_json_dict()


def dicomtool_json(dicomtool: Path, path: Path, scratch: Path):
    output = scratch / "own.json"
    result = subprocess.run([str(dicomtool), "convert", str(path), "--to", "json", "--output", str(output)],
                            capture_output=True, text=True, timeout=300)
    if result.returncode != 0:
        lines = (result.stderr or result.stdout).strip().splitlines()
        return None, f"exit {result.returncode}: {lines[-1] if lines else ''}"
    loaded = json.loads(output.read_text(encoding="utf-8"))
    if isinstance(loaded, list):
        loaded = loaded[0] if loaded else {}
    return loaded, None


def file_divergences(dicomtool: Path, path: Path, scratch: Path) -> list[dict]:
    try:
        oracle = oracle_json(path)
        oracle_error = None
    except Exception as error:  # the oracle refuses the file: whatever dicomtool does is not comparable
        oracle, oracle_error = None, f"{type(error).__name__}: {error}"
    own, own_error = dicomtool_json(dicomtool, path, scratch)
    if oracle is None and own is None:
        return []
    if oracle is None:
        return [{"kind": "pydicom-error", "path": "", "tag": "", "vr": "", "pydicom": oracle_error, "dicomtool": "converted"}]
    if own is None:
        return [{"kind": "dicomtool-error", "path": "", "tag": "", "vr": "", "pydicom": f"{len(oracle)} elements", "dicomtool": own_error}]
    # The DICOM JSON model carries the data set only (PS3.18 F.2.2): File Meta Information is not compared.
    oracle = {tag: value for tag, value in oracle.items() if not tag.startswith("0002")}
    own = {tag: value for tag, value in own.items() if not tag.startswith("0002")}
    out: list[dict] = []
    compare(oracle, own, "", out)
    return out


def covering_exception(record: dict, exceptions: list[dict]):
    for entry in exceptions:
        match = entry["match"]
        if all(any(fnmatch.fnmatchcase(str(record.get(key) or ""), pattern)
                   for pattern in ([patterns] if isinstance(patterns, str) else patterns))
               for key, patterns in match.items()):
            return entry
    return None


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--dicomtool", required=True, type=Path, help="built dicomtool executable")
    parser.add_argument("--corpus", action="append", type=Path,
                        help="directory of DICOM files (default: the data directory of the installed pydicom)")
    parser.add_argument("--exceptions", type=Path, default=Path(__file__).with_name("pydicom_json_differential_exceptions.json"))
    parser.add_argument("--report", type=Path, help="write every divergence, covered or not, as JSON")
    arguments = parser.parse_args()

    try:
        import pydicom
        import pydicom.data
    except ImportError:
        print("pydicom is not importable by this interpreter. Run the script with a Python that has pydicom installed, "
              "for example DICOM_DIFFERENTIAL_PYTHON=/path/to/venv/bin/python Scripts/conformance/run_pydicom_json_differential.sh.",
              file=sys.stderr)
        return 2
    if not arguments.dicomtool.is_file():
        print(f"dicomtool not found at {arguments.dicomtool}; build it with `swift build --product dicomtool`.", file=sys.stderr)
        return 2

    roots = arguments.corpus or [Path(pydicom.data.__file__).parent]
    exceptions = json.loads(arguments.exceptions.read_text(encoding="utf-8"))["exceptions"]
    used: set[str] = set()
    records: list[dict] = []
    files = corpus_files(roots)
    agreeing = 0
    with tempfile.TemporaryDirectory(prefix="pydicom-json-differential-") as scratch:
        for root, path in files:
            found = file_divergences(arguments.dicomtool, path, Path(scratch))
            agreeing += not found
            for record in found:
                record["file"] = path.relative_to(root).as_posix()
                entry = covering_exception(record, exceptions)
                record["exception"] = entry["id"] if entry else None
                if entry:
                    used.add(entry["id"])
                records.append(record)

    uncovered = [record for record in records if record["exception"] is None]
    stale = [entry["id"] for entry in exceptions if entry["id"] not in used]
    if arguments.report:
        arguments.report.write_text(json.dumps({"pydicom": pydicom.__version__, "files": len(files), "agreeing_files": agreeing,
                                                "divergences": records, "stale_exceptions": stale},
                                               ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
    for record in uncovered:
        print(f"DIVERGENCE {record['file']} {record['path'] or '-'} {record['kind']} vr={record['vr']}\n"
              f"    pydicom:   {record['pydicom']}\n    dicomtool: {record['dicomtool']}")
    covered: dict[str, int] = {}
    for record in records:
        if record["exception"]:
            covered[record["exception"]] = covered.get(record["exception"], 0) + 1
    disposition = {entry["id"]: entry["disposition"] for entry in exceptions}
    for identifier, count in sorted(covered.items(), key=lambda item: (disposition[item[0]], item[0])):
        print(f"{disposition[identifier]:13s} {count:5d}  {identifier}")
    for identifier in stale:
        print(f"STALE EXCEPTION {identifier}: it matches no divergence any more; remove it")
    pending = sum(count for identifier, count in covered.items() if disposition[identifier] == "pending-issue")
    print(f"pydicom {pydicom.__version__}: {len(files)} files, {agreeing} without divergence, {len(records)} divergences: "
          f"{len(records) - len(uncovered) - pending} justified, {pending} pending an issue, {len(uncovered)} not covered")
    return 1 if uncovered or stale else 0


if __name__ == "__main__":
    sys.exit(main())
