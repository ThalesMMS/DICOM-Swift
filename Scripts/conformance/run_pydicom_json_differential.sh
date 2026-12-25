#!/usr/bin/env bash
# Issue #3400: whole-file differential against pydicom through the DICOM JSON model.
#
# Builds dicomtool and runs pydicom_json_differential.py over the test files pydicom ships.
# The oracle needs a Python interpreter with pydicom installed; nothing is installed or
# downloaded here. Name the interpreter with DICOM_DIFFERENTIAL_PYTHON (default python3):
#
#   DICOM_DIFFERENTIAL_PYTHON=/path/to/venv/bin/python Scripts/conformance/run_pydicom_json_differential.sh
#
# Arguments are passed on to the Python script (--report FILE, --corpus DIR, --exceptions FILE).
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/../.."

ORACLE_PYTHON="${DICOM_DIFFERENTIAL_PYTHON:-python3}"
if ! "$ORACLE_PYTHON" -c 'import pydicom' > /dev/null 2>&1; then
  echo "pydicom is not importable by '$ORACLE_PYTHON'." >&2
  echo "Set DICOM_DIFFERENTIAL_PYTHON to an interpreter that has pydicom installed." >&2
  exit 2
fi

swift build --product dicomtool
exec "$ORACLE_PYTHON" Scripts/conformance/pydicom_json_differential.py \
  --dicomtool "$(swift build --show-bin-path)/dicomtool" "$@"
