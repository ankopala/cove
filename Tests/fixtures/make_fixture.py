#!/usr/bin/env python3
"""Generate tiny, valid PDFs used by the P0/P1 smoke tests."""

import argparse
from pathlib import Path


def page_content(page_number: int) -> bytes:
    subtitle = (
        "P0 universal static-library smoke test"
        if page_number == 1
        else f"P1 continuous-scroll fixture - page {page_number}"
    )
    return f"""0.92 0.94 0.96 rg
0 0 360 220 re f
BT
/F1 28 Tf
0.10 0.10 0.10 rg
36 150 Td
(Cove + MuPDF) Tj
/F1 14 Tf
0 -32 Td
({subtitle}) Tj
ET
0.20 0.50 0.80 rg
36 42 288 4 re f
""".encode("ascii")


def make_pdf(page_count: int) -> bytes:
    font_object = 3 + page_count * 2
    kids = " ".join(f"{3 + index * 2} 0 R" for index in range(page_count))
    objects = [
        b"<< /Type /Catalog /Pages 2 0 R >>",
        f"<< /Type /Pages /Kids [{kids}] /Count {page_count} >>".encode("ascii"),
    ]

    for index in range(page_count):
        content = page_content(index + 1)
        content_object = 4 + index * 2
        objects.append(
            f"<< /Type /Page /Parent 2 0 R /MediaBox [0 0 360 220] "
            f"/Resources << /Font << /F1 {font_object} 0 R >> >> "
            f"/Contents {content_object} 0 R >>".encode("ascii")
        )
        objects.append(
            b"<< /Length " + str(len(content)).encode("ascii") + b" >>\nstream\n"
            + content
            + b"endstream"
        )

    objects.append(b"<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>")

    pdf = bytearray(b"%PDF-1.4\n%\xe2\xe3\xcf\xd3\n")
    offsets = [0]
    for number, body in enumerate(objects, start=1):
        offsets.append(len(pdf))
        pdf.extend(f"{number} 0 obj\n".encode("ascii"))
        pdf.extend(body)
        pdf.extend(b"\nendobj\n")

    xref_offset = len(pdf)
    pdf.extend(f"xref\n0 {len(objects) + 1}\n".encode("ascii"))
    pdf.extend(b"0000000000 65535 f \n")
    for offset in offsets[1:]:
        pdf.extend(f"{offset:010d} 00000 n \n".encode("ascii"))
    pdf.extend(
        f"trailer\n<< /Size {len(objects) + 1} /Root 1 0 R >>\n"
        f"startxref\n{xref_offset}\n%%EOF\n".encode("ascii")
    )
    return bytes(pdf)


parser = argparse.ArgumentParser()
parser.add_argument("--pages", type=int, default=1)
parser.add_argument(
    "--output",
    type=Path,
    default=Path(__file__).with_name("p0-smoke.pdf"),
)
args = parser.parse_args()
if args.pages < 1:
    parser.error("--pages must be at least 1")

pdf_bytes = make_pdf(args.pages)
args.output.parent.mkdir(parents=True, exist_ok=True)
args.output.write_bytes(pdf_bytes)
print(f"Wrote {args.output} ({args.pages} pages, {len(pdf_bytes)} bytes)")
