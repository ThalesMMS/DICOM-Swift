#!/usr/bin/env python3
"""Generate the JPEG 2000 fixtures whose components have their own coding style or quantization (COC, QCC).

Test tooling only (Isis issue #3444). OpenJPEG (`opj_compress`, `opj_decompress`) is run as a separate program
and is never linked, vendored or committed. All sample values are synthetic patterns, licensed with this
repository.

    jpeg2000_component_override_corpus.py OUTPUT_DIRECTORY [--opj-compress PATH] [--opj-decompress PATH]

`opj_compress` takes one precision and one set of coding parameters for all the components of an image, so it
never writes a COC, and a QCC only as a copy of the QCD. Each fixture is therefore assembled here from codestreams
`opj_compress` wrote for one component each: the SIZ lists the components, the COD and QCD are those of the first
one, every other component whose COD or QCD body differs gets a COC or QCC with that body (T.800 A.6.2, A.6.5),
and the packets are interleaved in the progression order of the COD. Nothing is re-encoded: every packet is the
one OpenJPEG wrote. The reference of a fixture is what the unmodified `opj_decompress` reconstructs from the
assembled codestream, one component after the other as little-endian 16-bit words (`.raw`); a fixture is written
only when `opj_decompress` accepts it, and a reversible one only when that reconstruction is the source.

Two fixtures change a marker segment instead of only moving it, so their image is not the source and the
reference is `opj_decompress` alone:

- `declaredDepths` writes another precision for a component in the SIZ than the one it was coded with, which
  leaves the QCD shared and makes the step sizes of that component depend on its own depth (Equation E-3);
- `derived` rewrites an expounded QCD or QCC as a derived one (Sqcd 1, Equation E-5): the exponent of the LL
  band is raised until no subband loses a bit-plane, and the mantissa is the LL band's.
"""

import argparse
import hashlib
import json
import struct
import subprocess
import tempfile
from pathlib import Path

WIDTH, HEIGHT = 40, 36


def samples(bits, seed, width=WIDTH, height=HEIGHT):
    """A ramp with blocks of noise and a few inverted diagonals."""
    maximum = (1 << bits) - 1
    state = seed
    values = []
    for y in range(height):
        for x in range(width):
            state = (state * 6364136223846793005 + 1442695040888963407) & 0xFFFFFFFFFFFFFFFF
            noise = state >> 33
            base = ((x * 3 + y * 5) * maximum) // (width * 3 + height * 5)
            if (x // 8 + y // 8) % 3 == 0:
                base = noise % (maximum + 1)
            elif (x + y) % 11 == 0:
                base = maximum - base
            values.append(max(0, min(maximum, base + noise % 7 - 3)))
    return values


def pgx(values, bits, width=WIDTH, height=HEIGHT):
    header = b"PG ML + %d %d %d\n" % (bits, width, height)
    return header + (bytes(values) if bits <= 8 else struct.pack(">%dH" % len(values), *values))


def read_pgx(data):
    end = data.index(b"\n")
    fields = data[:end].split()
    bits, width, height = int(fields[-3].lstrip(b"+-")), int(fields[-2]), int(fields[-1])
    body = data[end + 1:]
    count = width * height
    if bits <= 8:
        return list(body[:count])
    order = ">" if fields[1] == b"ML" else "<"
    return list(struct.unpack("%s%dH" % (order, count), body[:2 * count]))


def sha256(data):
    return hashlib.sha256(data).hexdigest()


class Codestream:
    """One single-component codestream: its main-header segments and the packet data of each tile."""

    def __init__(self, data):
        assert data[:2] == b"\xff\x4f"
        self.segments = {}
        self.tiles = {}
        position = 2
        while data[position:position + 2] != b"\xff\x90":
            marker = data[position + 1]
            length = struct.unpack(">H", data[position + 2:position + 4])[0]
            self.segments[marker] = data[position + 4:position + 2 + length]
            position += 2 + length
        while data[position:position + 2] == b"\xff\x90":
            tile, psot, part, parts = struct.unpack(">HIBB", data[position + 4:position + 12])
            assert part == 0 and psot != 0, "one tile-part per tile"
            header = position + 12
            assert data[header:header + 2] == b"\xff\x93", "no tile-part header segments"
            self.tiles[tile] = data[header + 2:position + psot]
            position += psot
        assert data[position:position + 2] == b"\xff\xd9"
        self.siz = self.segments[0x51]
        self.cod = self.segments[0x52]
        self.qcd = self.segments[0x5C]
        self.depth_byte = self.siz[36]
        self.levels = self.cod[5]
        self.layers = struct.unpack(">H", self.cod[2:4])[0]

    def packets(self, tile):
        """The packets of a tile, split at the SOP marker segments OpenJPEG wrote, without them."""
        parts = self.tiles[tile].split(b"\xff\x91\x00\x04")
        assert parts[0] == b""
        return [part[2:] for part in parts[1:]]


def segment(marker, body):
    return bytes([0xFF, marker]) + struct.pack(">H", len(body) + 2) + body


def derived(quantization, levels):
    """An expounded Sqcd/SPqcd body as a derived one that keeps every bit-plane (Equation E-5)."""
    assert quantization[0] & 0x1F == 2
    values = struct.unpack(">%dH" % (3 * levels + 1), quantization[1:])
    exponent = values[0] >> 11
    for level in range(1, levels + 1):
        for value in values[3 * level - 2:3 * level + 1]:
            exponent = max(exponent, (value >> 11) + level - 1)
    assert exponent <= 31
    return bytes([(quantization[0] & 0xE0) | 1]) + struct.pack(">H", exponent << 11 | values[0] & 0x7FF)


def assemble(streams, order, declared_depths=None, derived_components=()):
    """One codestream whose components are the single-component `streams`."""
    first = streams[0]
    count = len(streams)
    siz = bytearray(first.siz[:34]) + struct.pack(">H", count)
    for index, stream in enumerate(streams):
        # Scod but for its precinct flag, the progression order, the layers and the component transformation.
        assert stream.siz[:34] == first.siz[:34] and stream.cod[1:5] == first.cod[1:5]
        assert stream.cod[0] & 0xFE == first.cod[0] & 0xFE
        depth = stream.depth_byte if declared_depths is None else declared_depths[index] - 1
        siz += bytes([depth]) + stream.siz[37:39]
    quantizations = [derived(stream.qcd, stream.levels) if index in derived_components else stream.qcd
                     for index, stream in enumerate(streams)]
    out = b"\xff\x4f" + segment(0x51, bytes(siz)) + segment(0x52, first.cod) + segment(0x5C, quantizations[0])
    markers = []
    for index, stream in enumerate(streams[1:], start=1):
        if stream.cod != first.cod:
            # Ccoc, Scoc (the precinct flag of Scod), SPcoc (SPcod).
            out += segment(0x53, bytes([index, stream.cod[0] & 0x01]) + stream.cod[5:])
            markers.append("COC")
        if quantizations[index] != quantizations[0]:
            out += segment(0x5D, bytes([index]) + quantizations[index])
            markers.append("QCC")
    for tile in sorted(first.tiles):
        if order == "CPRL":
            body = b"".join(stream.tiles[tile] for stream in streams)
        else:
            # Whole-band precincts: one packet per layer and resolution level in each component.
            packets = [stream.packets(tile) for stream in streams]
            layers = first.layers
            for stream, own in zip(streams, packets):
                assert len(own) == layers * (stream.levels + 1)
            top = max(stream.levels for stream in streams)
            sequence = []
            if order == "LRCP":
                for layer in range(layers):
                    for resolution in range(top + 1):
                        sequence += [(index, layer, resolution) for index, stream in enumerate(streams)
                                     if resolution <= stream.levels]
            else:
                assert order == "RPCL"
                for resolution in range(top + 1):
                    for index, stream in enumerate(streams):
                        if resolution <= stream.levels:
                            sequence += [(index, layer, resolution) for layer in range(layers)]
            body = b""
            for number, (index, layer, resolution) in enumerate(sequence):
                # The sources are coded LRCP: layer, then resolution level.
                packet = packets[index][layer * (streams[index].levels + 1) + resolution]
                body += b"\xff\x91\x00\x04" + struct.pack(">H", number & 0xFFFF) + packet
        out += segment(0x90, struct.pack(">HIBB", tile, 14 + len(body), 0, 1)) + b"\xff\x93" + body
    return out + b"\xff\xd9", markers


PROGRESSION_BYTE = {"LRCP": 0, "RLCP": 1, "RPCL": 2, "PCRL": 3, "CPRL": 4}

# id, progression of the assembled codestream, then one entry per component: precision, seed and the
# `opj_compress` options of that component.
FIXTURES = [
    {"id": "qcc-expounded-97-u8-u12", "order": "CPRL", "reversible": False,
     "about": "9-7 components of 8 and 12 bits: the second one's step sizes come in an expounded QCC",
     "components": [(8, 11, "-I -n 4 -r 3"), (12, 12, "-I -n 4 -r 3")]},
    {"id": "qcd-shared-97-u8-declared-u12", "order": "CPRL", "reversible": False, "declaredDepths": [8, 12],
     "about": "two 8-bit 9-7 components under one QCD, the second declared 12-bit in the SIZ",
     "components": [(8, 21, "-I -n 4 -r 3"), (8, 22, "-I -n 4 -r 3")]},
    {"id": "qcc-derived-97-u8-u12", "order": "CPRL", "reversible": False, "derived": [1],
     "about": "as qcc-expounded-97-u8-u12 with the QCC rewritten as scalar derived",
     "components": [(8, 11, "-I -n 4 -r 3"), (12, 12, "-I -n 4 -r 3")]},
    {"id": "qcd-derived-97-u8", "order": "CPRL", "reversible": False, "derived": [0],
     "about": "one 9-7 component whose QCD is rewritten as scalar derived",
     "components": [(8, 31, "-I -n 4 -r 3")]},
    {"id": "qcc-reversible-53-u8-u12", "order": "CPRL", "reversible": True,
     "about": "5-3 components of 8 and 12 bits: the second one's exponents come in a QCC without quantization",
     "components": [(8, 41, "-n 4"), (12, 42, "-n 4")]},
    {"id": "coc-53-levels-blocks-precincts", "order": "CPRL", "reversible": True,
     "about": "5-3 components with 4 and 2 decomposition levels, 64x64 and 16x16 code-blocks, the second with "
              "precincts and 12 bits",
     "components": [(8, 51, "-n 5 -b 64,64"), (12, 52, "-n 3 -b 16,16 -c [16,16],[16,16],[8,8]")]},
    {"id": "coc-97-in-53-block-style", "order": "CPRL", "reversible": False,
     "about": "a 5-3 component and a 9-7 one with every code-block style bit, 3 and 4 decomposition levels",
     "components": [(8, 61, "-n 4"), (8, 62, "-I -n 5 -r 3 -M 63 -b 32,32")]},
    {"id": "coc-53-in-97", "order": "CPRL", "reversible": False,
     "about": "a 9-7 component of 12 bits and a 5-3 one of 8 bits with fewer decomposition levels",
     "components": [(12, 71, "-I -n 5 -r 3"), (8, 72, "-n 2 -b 8,8")]},
    {"id": "coc-53-tiles", "order": "CPRL", "reversible": True,
     "about": "2x2 tiles of 5-3 components with 3 and 1 decomposition levels",
     "components": [(8, 81, "-n 4 -t 24,20"), (12, 82, "-n 2 -t 24,20 -b 16,16")]},
    {"id": "coc-53-layers", "order": "CPRL", "reversible": False,
     "about": "three quality layers of 5-3 components with 3 and 2 decomposition levels",
     "components": [(8, 91, "-n 4 -r 6,3,1.5"), (12, 92, "-n 3 -r 6,3,1.5 -b 16,16")]},
    {"id": "coc-53-lrcp", "order": "LRCP", "reversible": True,
     "about": "LRCP over 5-3 components with 3, 1 and 0 decomposition levels: the higher resolution levels hold "
              "packets of the first component only",
     "components": [(8, 101, "-n 4 -SOP"), (12, 102, "-n 2 -SOP"), (8, 103, "-n 1 -SOP")]},
    {"id": "coc-53-rpcl", "order": "RPCL", "reversible": True,
     "about": "RPCL over 5-3 components with 1 and 3 decomposition levels, two quality layers",
     "components": [(8, 111, "-n 2 -SOP -r 2,1"), (12, 112, "-n 4 -SOP -r 2,1")]},
]


def run(arguments):
    subprocess.run(arguments, check=True, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("output", type=Path)
    parser.add_argument("--opj-compress", default="opj_compress")
    parser.add_argument("--opj-decompress", default="opj_decompress")
    arguments = parser.parse_args()
    arguments.output.mkdir(parents=True, exist_ok=True)
    version = subprocess.run([arguments.opj_compress, "-h"], capture_output=True, text=True).stdout
    version = next(line.split()[-1].rstrip(".") for line in version.splitlines() if "openjp2 library" in line)
    manifest = {
        "version": 1,
        "issue": 3444,
        "license": "Repository license",
        "provenance": "Synthetic sample patterns (no patient data). Each component was coded alone by opj_compress; "
                      "Scripts/conformance/jpeg2000_component_override_corpus.py assembled the codestreams and "
                      "opj_decompress reconstructed the references.",
        "oracle": {"name": "OpenJPEG opj_compress and opj_decompress, unmodified", "version": version},
        "columns": WIDTH,
        "rows": HEIGHT,
        "fixtures": [],
    }
    with tempfile.TemporaryDirectory() as scratch:
        scratch = Path(scratch)
        for fixture in FIXTURES:
            streams, sources = [], []
            source_order = "CPRL" if fixture["order"] == "CPRL" else "LRCP"
            for index, (bits, seed, options) in enumerate(fixture["components"]):
                values = samples(bits, seed)
                sources.append(values)
                source = scratch / ("%s-%d.pgx" % (fixture["id"], index))
                source.write_bytes(pgx(values, bits))
                coded = scratch / ("%s-%d.j2k" % (fixture["id"], index))
                run([arguments.opj_compress, "-i", str(source), "-o", str(coded), "-p", source_order] + options.split())
                stream = Codestream(coded.read_bytes())
                # The assembled codestream states its own progression order in the COD.
                stream.cod = stream.cod[:1] + bytes([PROGRESSION_BYTE[fixture["order"]]]) + stream.cod[2:]
                streams.append(stream)
            codestream, markers = assemble(streams, fixture["order"], fixture.get("declaredDepths"),
                                           fixture.get("derived", ()))
            path = scratch / (fixture["id"] + ".j2k")
            path.write_bytes(codestream)
            run([arguments.opj_decompress, "-i", str(path), "-o", str(scratch / (fixture["id"] + ".pgx"))])
            count = len(streams)
            reference = []
            for index in range(count):
                # opj_decompress writes one PGX file per component, numbered.
                reference.append(read_pgx((scratch / ("%s_%d.pgx" % (fixture["id"], index))).read_bytes()))
            if fixture["reversible"]:
                assert reference == sources, fixture["id"]
            raw = b"".join(struct.pack("<%dH" % len(plane), *plane) for plane in reference)
            (arguments.output / (fixture["id"] + ".j2k")).write_bytes(codestream)
            (arguments.output / (fixture["id"] + ".raw")).write_bytes(raw)
            manifest["fixtures"].append({
                "id": fixture["id"],
                "about": fixture["about"],
                "path": fixture["id"] + ".j2k",
                "sha256": sha256(codestream),
                "reference": fixture["id"] + ".raw",
                "referenceSHA256": sha256(raw),
                "progression": fixture["order"],
                "componentOverrides": markers,
                "referenceIsTheSource": fixture["reversible"],
                "components": [
                    {"precision": fixture["declaredDepths"][index] if "declaredDepths" in fixture else bits,
                     "codedPrecision": bits, "seed": seed, "encoderOptions": "-p %s %s" % (source_order, options)}
                    for index, (bits, seed, options) in enumerate(fixture["components"])
                ],
            })
    (arguments.output / "manifest.json").write_text(json.dumps(manifest, indent=2) + "\n")


if __name__ == "__main__":
    main()
