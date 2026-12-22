"""Writes mobile/shared/signed/*.pdf: one page with text, a text field and a highlight, then signed.
Read by the web, iOS and Android tests of saving after a signature. The signer is a throwaway certificate.

`signed` has a classic cross-reference table, `signed-streams` object and cross-reference streams, `certified` is a
certification signature that allows filling in forms but no marks, `locked` one that allows no changes.
Run: server/.venv/bin/python server/tests/make_signed_fixtures.py
"""
from __future__ import annotations

import datetime as dt
import io
import sys
from pathlib import Path

import pikepdf
from cryptography import x509
from cryptography.hazmat.primitives import hashes, serialization
from cryptography.hazmat.primitives.asymmetric import rsa
from cryptography.hazmat.primitives.serialization import pkcs12
from cryptography.x509.oid import NameOID
from pyhanko.pdf_utils.incremental_writer import IncrementalPdfFileWriter
from pyhanko.sign import fields, signers

sys.path.insert(0, str(Path(__file__).parent))
from make_encrypted_fixtures import sample  # noqa: E402

OUT = Path(__file__).resolve().parents[2] / "mobile" / "shared" / "signed"


def signer() -> signers.SimpleSigner:
    key = rsa.generate_private_key(public_exponent=65537, key_size=2048)
    name = x509.Name([x509.NameAttribute(NameOID.COMMON_NAME, "Test signer")])
    now = dt.datetime(2026, 1, 1, tzinfo=dt.timezone.utc)
    cert = (x509.CertificateBuilder().subject_name(name).issuer_name(name).public_key(key.public_key())
            .serial_number(x509.random_serial_number()).not_valid_before(now).not_valid_after(now + dt.timedelta(days=7300))
            .add_extension(x509.KeyUsage(True, True, False, False, False, False, False, False, False), critical=True)
            .sign(key, hashes.SHA256()))
    p12 = pkcs12.serialize_key_and_certificates(b"test", key, cert, None, serialization.NoEncryption())
    return signers.SimpleSigner.load_pkcs12_data(p12, other_certs=[], passphrase=None)


def main() -> None:
    OUT.mkdir(parents=True, exist_ok=True)
    who = signer()
    kinds = {
        "signed": (pikepdf.ObjectStreamMode.disable, {}),
        "signed-streams": (pikepdf.ObjectStreamMode.generate, {}),
        "certified": (pikepdf.ObjectStreamMode.disable, dict(certify=True, docmdp_permissions=fields.MDPPerm.FILL_FORMS)),
        "locked": (pikepdf.ObjectStreamMode.disable, dict(certify=True, docmdp_permissions=fields.MDPPerm.NO_CHANGES)),
    }
    for name, (streams, extra) in kinds.items():
        buf = io.BytesIO()
        pdf = sample()
        pdf.docinfo["/Title"] = "Signed sample"
        pdf.save(buf, object_stream_mode=streams)
        writer = IncrementalPdfFileWriter(buf)
        fields.append_signature_field(writer, fields.SigFieldSpec(sig_field_name="Signature1", on_page=0, box=(320, 480, 520, 540)))
        meta = signers.PdfSignatureMetadata(field_name="Signature1", md_algorithm="sha256", **extra)
        out = signers.PdfSigner(meta, signer=who).sign_pdf(writer)
        (OUT / f"{name}.pdf").write_bytes(out.getvalue())


if __name__ == "__main__":
    main()
