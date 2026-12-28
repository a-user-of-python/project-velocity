#!/usr/bin/env python3
"""Bundle web modules + Three.js into single Velocity/game.html for the shell."""
import base64, pathlib, re
root=pathlib.Path(__file__).parent
three=(root/"three.min.js").read_bytes()
mods=["util","terrain","graphics","aircraft","flying","damage","hostiles",
      "scoring","controls","audio","ui","main"]
html=(root/"index.html").read_text()
b64=base64.b64encode(three).decode()
html=html.replace('<script src="three.js"></script>',
 f'<script src="data:application/javascript;base64,{b64}"></script>')
bundle="\n".join(f"// ===== {m}.js =====\n"+(root/f"{m}.js").read_text() for m in mods)
html=html.replace("<!--MODULES-->",f"<script>\n{bundle}\n</script>")
out=root.parent/"Velocity"/"game.html"
out.write_text(html)
print(out, len(html))
