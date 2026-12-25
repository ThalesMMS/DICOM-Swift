#!/usr/bin/env python3
"""Generate the lossless arithmetic JPEG (SOF11) fixtures with the ISO/IEC 10918-1 reference codec.

Test tooling only (Isis issue #3394). The reference codec is the `jpeg` executable of Thomas Richter's libjpeg
(https://github.com/thorfdbg/libjpeg, GPL): it is run as a separate program and is never linked, vendored or
committed. All sample values are synthetic patterns, licensed with this repository.

    jpeg_lossless_arithmetic_corpus.py --encoder /path/to/jpeg --decoder /path/to/jpeg OUTPUT_DIRECTORY \
        [--dicom-output DIRECTORY]

Each source image is encoded with `jpeg -p -c -a` (predictive lossless, no colour transform, arithmetic coding),
with and without a restart interval of one line, decoded again with `jpeg -c` and compared with the source: a
fixture is written only when the reference decoder returns the source sample for sample.

At commit 702114c the reference encoder refuses every `-p` encode ("DQT marker missing"): the entropy table
selector of a scan is taken from the quantization tables, which a lossless frame does not have. `--encoder` may
therefore name a build whose table selection falls back to the component rule when no quantization table exists;
`--decoder` names an unmodified build, which is the one that qualifies each codestream.

`--dicom-output` also wraps two of the codestreams in Secondary Capture objects under the retired transfer syntax
1.2.840.10008.1.2.4.58, each next to the source samples as the viewer receives them (little-endian words for
12-bit grayscale, interleaved bytes for 8-bit RGB): the fixtures of the app's pixel provider test.
"""

import argparse
import hashlib
import json
import struct
import subprocess
import tempfile
from pathlib import Path

WIDTH, HEIGHT = 37, 29
PROFILES = [("gray8", 1, 8), ("gray12", 1, 12), ("gray16", 1, 16), ("rgb8", 3, 8), ("rgb12", 3, 12)]


def samples(components, bits, seed):
    """Ramps, inverted diagonals and blocks of noise, so that every conditioning category is visited."""
    maximum = (1 << bits) - 1
    state = seed
    values = []
    for y in range(HEIGHT):
        for x in range(WIDTH):
            for component in range(components):
                state = (state * 6364136223846793005 + 1442695040888963407) & 0xFFFFFFFFFFFFFFFF
                noise = state >> 33
                if component == 0:
                    base = x * (maximum // (WIDTH - 1))
                elif component == 1:
                    base = y * (maximum // (HEIGHT - 1))
                else:
                    base = ((x ^ y) * maximum) // max(WIDTH, HEIGHT)
                if (x // 8 + y // 8) % 3 == 0:
                    base = noise % (maximum + 1)
                elif (x + y) % 11 == 0:
                    base = maximum - base
                values.append(max(0, min(maximum, base + noise % 7 - 3)))
    return values


def pnm(values, components, bits):
    header = b"%s\n%d %d\n%d\n" % (b"P6" if components == 3 else b"P5", WIDTH, HEIGHT, (1 << bits) - 1)
    return header + (bytes(values) if bits <= 8 else struct.pack(">%dH" % len(values), *values))


def sha256(data):
    return hashlib.sha256(data).hexdigest()


def element(group, number, vr, value):
    if len(value) % 2:
        value += b"\x00" if vr in ("UI", "OB") else b" "
    tag = struct.pack("<HH", group, number)
    if vr in ("OB", "OW", "SQ", "UN"):
        return tag + vr.encode() + b"\x00\x00" + struct.pack("<I", len(value)) + value
    return tag + vr.encode() + struct.pack("<H", len(value)) + value


def part10(jpeg, components, bits, serial):
    """A Secondary Capture object, Explicit VR Little Endian data set, one fragment after an empty offset table."""
    us = lambda value: struct.pack("<H", value)
    sop_class, instance = b"1.2.840.10008.5.1.4.1.1.7", b"2.25.33940%d" % serial
    meta = (element(2, 1, "OB", b"\x00\x01") + element(2, 2, "UI", sop_class) + element(2, 3, "UI", instance)
            + element(2, 0x10, "UI", b"1.2.840.10008.1.2.4.58") + element(2, 0x12, "UI", b"2.25.3394999"))
    data = (element(8, 0x16, "UI", sop_class) + element(8, 0x18, "UI", instance) + element(8, 0x60, "CS", b"OT")
            + element(0x10, 0x10, "PN", b"SYNTHETIC^CORPUS") + element(0x10, 0x20, "LO", b"SYNTHETIC3394")
            + element(0x20, 0x0D, "UI", b"2.25.3394000") + element(0x20, 0x0E, "UI", b"2.25.3394100")
            + element(0x28, 2, "US", us(components))
            + element(0x28, 4, "CS", b"RGB" if components == 3 else b"MONOCHROME2")
            + (element(0x28, 6, "US", us(0)) if components == 3 else b"")
            + element(0x28, 0x10, "US", us(HEIGHT)) + element(0x28, 0x11, "US", us(WIDTH))
            + element(0x28, 0x100, "US", us(16 if bits > 8 else 8)) + element(0x28, 0x101, "US", us(bits))
            + element(0x28, 0x102, "US", us(bits - 1)) + element(0x28, 0x103, "US", us(0)))
    fragment = jpeg + (b"\x00" if len(jpeg) % 2 else b"")
    pixel_data = (struct.pack("<HH", 0x7FE0, 0x0010) + b"OB\x00\x00" + struct.pack("<I", 0xFFFFFFFF)
                  + struct.pack("<HHI", 0xFFFE, 0xE000, 0)
                  + struct.pack("<HHI", 0xFFFE, 0xE000, len(fragment)) + fragment
                  + struct.pack("<HHI", 0xFFFE, 0xE0DD, 0))
    return bytes(128) + b"DICM" + element(2, 0, "UL", struct.pack("<I", len(meta))) + meta + data + pixel_data


def generate(output, encoder, decoder, dicom_output=None):
    output.mkdir(parents=True, exist_ok=True)
    fixtures = []
    with tempfile.TemporaryDirectory() as work:
        work = Path(work)
        for index, (name, components, bits) in enumerate(PROFILES):
            source = pnm(samples(components, bits, 3394 + index), components, bits)
            source_name = f"{name}.{'ppm' if components == 3 else 'pgm'}"
            (work / source_name).write_bytes(source)
            (output / source_name).write_bytes(source)
            for suffix, options in [("", []), ("-restart", ["-z", str(WIDTH)])]:
                arguments = ["-p", "-c", "-a"] + options
                jpeg_name = f"sof11-{name}{suffix}.jpg"
                subprocess.run([encoder] + arguments + [str(work / source_name), str(work / jpeg_name)],
                               check=True, capture_output=True)
                jpeg = (work / jpeg_name).read_bytes()
                if b"\xff\xcb" not in jpeg[:64]:
                    raise SystemExit(f"{jpeg_name}: the encoder did not write an SOF11 frame")
                subprocess.run([decoder, "-c", str(work / jpeg_name), str(work / "decoded")], check=True, capture_output=True)
                if (work / "decoded").read_bytes() != source:
                    raise SystemExit(f"{jpeg_name}: the reference decoder does not return the source")
                (output / jpeg_name).write_bytes(jpeg)
                if dicom_output and jpeg_name in ("sof11-gray12-restart.jpg", "sof11-rgb8.jpg"):
                    dicom_output.mkdir(parents=True, exist_ok=True)
                    values = samples(components, bits, 3394 + index)
                    (dicom_output / (jpeg_name[:-4] + ".dcm")).write_bytes(part10(jpeg, components, bits, index))
                    (dicom_output / (jpeg_name[:-4] + (".rgb8" if components == 3 else ".gray16"))).write_bytes(
                        bytes(values) if bits <= 8 else struct.pack("<%dH" % len(values), *values))
                fixtures.append({
                    "id": jpeg_name[:-4], "path": jpeg_name, "sha256": sha256(jpeg),
                    "source": source_name, "sourceSHA256": sha256(source),
                    "columns": WIDTH, "rows": HEIGHT, "components": components, "precision": bits,
                    "predictor": 4, "restartIntervalLines": 1 if options else 0,
                    "encoderOptions": " ".join(arguments), "decoderOptions": "-c",
                })
    manifest = {
        "version": 1,
        "issue": 3394,
        "license": "Repository license",
        "provenance": "Synthetic sample patterns (no patient data), encoded and decoded by the ISO/IEC 10918-1 "
                      "reference codec run as a separate executable.",
        "oracle": {
            "name": "libjpeg (Thomas Richter), jpeg command-line tool",
            "source": "https://github.com/thorfdbg/libjpeg",
            "commit": "702114c",
            "encoder": "Built with the scan table selection falling back to the component rule when the frame has no "
                       "quantization table; the unmodified encoder refuses every -p encode at this commit.",
            "decoder": "Unmodified build; each codestream is committed only after it decodes to its source.",
        },
        "fixtures": fixtures,
    }
    (output / "manifest.json").write_text(json.dumps(manifest, indent=2) + "\n")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("output", type=Path)
    parser.add_argument("--encoder", required=True)
    parser.add_argument("--decoder", required=True)
    parser.add_argument("--dicom-output", type=Path)
    arguments = parser.parse_args()
    generate(arguments.output, arguments.encoder, arguments.decoder, arguments.dicom_output)
