"""Writes the two metadata fixtures of this folder. Pillow 13 is needed. The pictures are made from
formulas, the ICC profile is Pillow's own sRGB one, repeated tags and padding are synthetic.

camera.jpg  EXIF little-endian: orientation 6, 300 x 240 per inch; JFIF density 300 x 240 per inch; an ICC
            profile in two chunks; an XMP packet; a comment
motorola.jpg  EXIF big-endian: orientation 3, 118 x 118 per centimetre; JFIF density 1:1 without a unit
"""
import io
import os
import struct

from PIL import Image, ImageCms

HERE = os.path.dirname(os.path.abspath(__file__))


def picture(w, h):
    return Image.frombytes("RGB", (w, h), bytes(
        v for y in range(h) for x in range(w)
        for v in (x * 255 // (w - 1), y * 255 // (h - 1), (x + y) * 255 // (w + h - 2))))


def exif(order, orientation, xres, yres, unit):
    """A TIFF block with four tags: 0x0112, 0x011A, 0x011B, 0x0128."""
    e = "<" if order == b"II" else ">"
    data = 8 + 2 + 4 * 12 + 4
    out = order + struct.pack(e + "HI", 42, 8) + struct.pack(e + "H", 4)
    out += struct.pack(e + "HHIHH", 0x0112, 3, 1, orientation, 0)
    out += struct.pack(e + "HHII", 0x011A, 5, 1, data)
    out += struct.pack(e + "HHII", 0x011B, 5, 1, data + 8)
    out += struct.pack(e + "HHIHH", 0x0128, 3, 1, unit, 0)
    out += struct.pack(e + "I", 0)
    return out + struct.pack(e + "IIII", *xres, *yres)


def segment(marker, body):
    return bytes([0xFF, marker]) + struct.pack(">H", len(body) + 2) + body


def with_segments(jpeg, segments):
    """Puts segments behind the JFIF segment Pillow wrote."""
    end = 4 + struct.unpack(">H", jpeg[4:6])[0]
    assert jpeg[2:4] == b"\xff\xe0"
    return jpeg[:end] + b"".join(segments) + jpeg[end:]


def save(im, **kw):
    b = io.BytesIO()
    im.save(b, "JPEG", quality=80, **kw)
    return b.getvalue()


if __name__ == "__main__":
    icc = ImageCms.ImageCmsProfile(ImageCms.createProfile("sRGB")).tobytes()
    half = len(icc) // 2
    xmp = (b'<?xpacket begin="" id="W5M0MpCehiHzreSzNTczkc9d"?><x:xmpmeta xmlns:x="adobe:ns:meta/">'
           b'<rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#"/></x:xmpmeta><?xpacket end="r"?>')
    camera = with_segments(save(picture(24, 16), dpi=(300, 240)), [
        segment(0xE1, b"Exif\0\0" + exif(b"II", 6, (300, 1), (240, 1), 2)),
        segment(0xE1, b"http://ns.adobe.com/xap/1.0/\0" + xmp),
        segment(0xE2, b"ICC_PROFILE\0" + bytes([1, 2]) + icc[:half]),
        segment(0xE2, b"ICC_PROFILE\0" + bytes([2, 2]) + icc[half:]),
        segment(0xFE, b"made from formulas"),
    ])
    motorola = with_segments(save(picture(16, 24)), [
        segment(0xE1, b"Exif\0\0" + exif(b"MM", 3, (11811, 100), (11811, 100), 3)),
    ])
    for name, data in (("camera.jpg", camera), ("motorola.jpg", motorola)):
        with open(os.path.join(HERE, name), "wb") as f:
            f.write(data)
    with open(os.path.join(HERE, "camera.icc"), "wb") as f:
        f.write(icc)
