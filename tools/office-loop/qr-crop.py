#!/usr/bin/env python3
"""يقصّ الـQR من إطار شاشة ويكبّره قبل فك التشفير.

الفك على الإطار الكامل (1080 عرض) ممكن يفشل لو الكود صغير أو الخلفية داكنة.
مكان العنصر بييجي من الصفحة نفسها (getBoundingClientRect) بالسنتيمترات
المنطقية، فبنحوّله لمقاس الصورة ونقصّ حواليه هامش.

الاستخدام:
  qr-crop.py <src.png> <dst.png> "left,top,width,height,innerWidth"
"""
import sys
from PIL import Image

src, dst, rect = sys.argv[1], sys.argv[2], sys.argv[3]
left, top, width, height, inner = [float(v) for v in rect.split(',')]
image = Image.open(src)
scale = image.size[0] / inner
pad = 8
box = (
    max(0, int((left - pad) * scale)),
    max(0, int((top - pad) * scale)),
    min(image.size[0], int((left + width + pad) * scale)),
    min(image.size[1], int((top + height + pad) * scale)),
)
crop = image.crop(box)
crop = crop.resize((crop.size[0] * 3, crop.size[1] * 3), Image.LANCZOS)
crop.save(dst)
print('cropped', box, '->', crop.size)
