import sys
from pathlib import Path

source, family, width_str, default_plate, out_dir = sys.argv[1:6]
width = int(width_str)
out = Path(out_dir)

sys.path.insert(0, source)
import drawings
import generate

variants = generate.FAMILIES[family]["variants"]
plate_names = [p_slug.split("-", 1)[-1] for p_slug, *_ in drawings.PLATES]
if default_plate and default_plate not in plate_names:
    raise SystemExit(
        f"error: unknown plate {default_plate!r}; expected one of: {', '.join(plate_names)}"
    )

for (p_slug, plate, title, draw), name in zip(drawings.PLATES, plate_names, strict=True):
    for variant in ("light", "dark"):
        pp = generate.plate_palette(variants[variant])
        sheet = drawings.Sheet(pp, plate, title)
        draw(sheet)
        generate.render(sheet.svg(), out / f"{family}-{name}-{variant}.png", width=width)

(out / "plates.txt").write_text("\n".join(f"{family}-{name}" for name in plate_names) + "\n")
