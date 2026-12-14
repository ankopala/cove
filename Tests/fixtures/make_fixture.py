#!/usr/bin/env python3
"""Generate tiny, valid PDFs used by the Core and reader smoke tests."""

import argparse
from pathlib import Path


def page_content(page_number: int, navigation: bool = False) -> bytes:
    subtitle = (
        "P0 universal static-library smoke test"
        if page_number == 1
        else f"P1 continuous-scroll fixture - page {page_number}"
    )
    link_content = """BT
/F1 12 Tf
0.10 0.10 0.10 rg
36 72 Td
(Go to page 3) Tj
0 -24 Td
(Example website) Tj
ET
""" if navigation and page_number == 1 else ""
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
{link_content}0.20 0.50 0.80 rg
36 42 288 4 re f
""".encode("ascii")


def make_pdf(page_count: int, navigation: bool = False, vector: bool = False, a4: bool = False) -> bytes:
    media = "595 842" if a4 else "360 220"
    font_object = 3 + page_count * 2
    outline_root = font_object + 1
    chapter_one = font_object + 2
    section_one = font_object + 3
    chapter_two = font_object + 4
    internal_link = font_object + 5
    external_link = font_object + 6
    kids = " ".join(f"{3 + index * 2} 0 R" for index in range(page_count))
    outline_entry = f" /Outlines {outline_root} 0 R /PageMode /UseOutlines" if navigation else ""
    objects = [
        f"<< /Type /Catalog /Pages 2 0 R{outline_entry} >>".encode("ascii"),
        f"<< /Type /Pages /Kids [{kids}] /Count {page_count} >>".encode("ascii"),
    ]

    shapes = b"".join(
        f"{i % 320} {i % 200} 3 3 re f\n".encode("ascii") for i in range(1000)
    ) if vector else b""
    for index in range(page_count):
        content = page_content(index + 1, navigation=navigation) + shapes
        content_object = 4 + index * 2
        annotations = (
            f" /Annots [{internal_link} 0 R {external_link} 0 R]"
            if navigation and index == 0
            else ""
        )
        objects.append(
            f"<< /Type /Page /Parent 2 0 R /MediaBox [0 0 {media}] "
            f"/Resources << /Font << /F1 {font_object} 0 R >> >> "
            f"/Contents {content_object} 0 R{annotations} >>".encode("ascii")
        )
        objects.append(
            b"<< /Length " + str(len(content)).encode("ascii") + b" >>\nstream\n"
            + content
            + b"endstream"
        )

    objects.append(b"<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>")
    if navigation:
        second_page = 5
        third_page = 7
        objects.extend([
            f"<< /Type /Outlines /First {chapter_one} 0 R /Last {chapter_two} 0 R /Count 3 >>".encode("ascii"),
            f"<< /Title (Chapter 1) /Parent {outline_root} 0 R /Next {chapter_two} 0 R "
            f"/First {section_one} 0 R /Last {section_one} 0 R /Count 1 /Dest [3 0 R /Fit] >>".encode("ascii"),
            f"<< /Title (Section 1.1) /Parent {chapter_one} 0 R "
            f"/Dest [{second_page} 0 R /XYZ 36 200 null] >>".encode("ascii"),
            f"<< /Title (Chapter 2) /Parent {outline_root} 0 R /Prev {chapter_one} 0 R "
            f"/Dest [{third_page} 0 R /Fit] >>".encode("ascii"),
            b"<< /Type /Annot /Subtype /Link /Rect [32 66 150 86] /Border [0 0 0] "
            + f"/Dest [{third_page} 0 R /XYZ 36 200 null] >>".encode("ascii"),
            b"<< /Type /Annot /Subtype /Link /Rect [32 42 160 62] /Border [0 0 0] "
            b"/A << /S /URI /URI (https://example.com) >> >>",
        ])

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
parser.add_argument("--a4", action="store_true", help="Use a 595 by 842 point page")
parser.add_argument("--vector", action="store_true", help="Add 1000 vector rectangles per page")
parser.add_argument("--navigation", action="store_true", help="Add an outline and internal/external links")
parser.add_argument(
    "--output",
    type=Path,
    default=Path(__file__).with_name("p0-smoke.pdf"),
)
args = parser.parse_args()
if args.pages < 1:
    parser.error("--pages must be at least 1")
if args.navigation and args.pages < 3:
    parser.error("--navigation requires at least 3 pages")

pdf_bytes = make_pdf(args.pages, navigation=args.navigation, vector=args.vector, a4=args.a4)
args.output.parent.mkdir(parents=True, exist_ok=True)
args.output.write_bytes(pdf_bytes)
print(f"Wrote {args.output} ({args.pages} pages, {len(pdf_bytes)} bytes)")
