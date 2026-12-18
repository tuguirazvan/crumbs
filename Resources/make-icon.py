# Draws the Crumbs mark: three soft, rounded-triangle crumbs. Usage: python3 make-icon.py <output.svg>
import math, sys
SCALE, SOFT = 1.22, 0.085            # SOFT: 0 is a circle, about 0.1 has straight sides
CRUMBS = [(232, 295, 84, 2), (428, 448, 82, 184), (268, 574, 84, 173)]   # x, y, radius, rotation
cx, cy = 327, 433                    # middle of the group
def crumb(x, y, r, turn, n=24):
    def point(t):
        d = r * (1 + SOFT * math.cos(3 * (t - math.radians(turn))))
        return 512 + (x - cx + d * math.cos(t)) * SCALE, 512 + (y - cy + d * math.sin(t)) * SCALE
    p = [point(2 * math.pi * i / n) for i in range(n)]
    s = "M%.1f %.1f" % p[0]
    for i in range(n):
        a, b, c, d = p[i - 1], p[i], p[(i + 1) % n], p[(i + 2) % n]
        s += "C%.1f %.1f %.1f %.1f %.1f %.1f" % (b[0] + (c[0] - a[0]) / 6, b[1] + (c[1] - a[1]) / 6,
                                                c[0] - (d[0] - b[0]) / 6, c[1] - (d[1] - b[1]) / 6, *c)
    return s + "Z"
path = "".join(crumb(*c) for c in CRUMBS)
open(sys.argv[1], "w").write(f'<svg xmlns="http://www.w3.org/2000/svg" width="1024" height="1024" viewBox="0 0 1024 1024"><path fill="#FFFFFF" d="{path}"/></svg>')
