"""Checks PDFs saved after a signature: python server/tests/check_signed.py <folder>. The signer's own certificate is trusted."""
import sys
from pathlib import Path

import pikepdf

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from app.signing import verify_pdf  # noqa: E402

for path in sorted(Path(sys.argv[1]).glob("*.pdf")):
    with pikepdf.open(path) as pdf:
        problems = pdf.check_pdf_syntax()
    for s in verify_pdf(path.read_bytes()):
        print(path.name, s["field"], "intact" if s["intact"] and s["valid"] else "BROKEN", s.get("coverage"), s.get("modification_level"),
              "allowed" if s.get("docmdp_ok") else "NOT ALLOWED", s.get("error", ""), problems)
