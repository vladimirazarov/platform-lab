#!/usr/bin/env python3
"""Plot Prometheus range queries for a drill window as one SVG, without dependencies.

    scripts/plot-drill.py OUT.svg START END "Title" "panel title|PromQL" ["panel|PromQL" ...]

START and END are RFC 3339 times (UTC). Each panel draws every series its query returns,
labelled by the series' labels. Vertical marks: MARKS="16:35:34=stop,16:40:38=start".
The graphs are the same queries the Grafana dashboard uses, drawn from the same Prometheus.
"""
import datetime as dt
import json
import os
import ssl
import sys
import urllib.parse
import urllib.request

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
CTX = ssl.create_default_context(cafile=os.path.join(ROOT, ".lab", "ca.crt"))
COLORS = ["#2a6fdb", "#d6453d", "#2e9e5b", "#d18a1a", "#7a4fc4", "#1b9aa6", "#888"]


def parse(t):
    return dt.datetime.strptime(t, "%Y-%m-%dT%H:%M:%SZ").replace(tzinfo=dt.timezone.utc)


def query(q, start, end, step):
    url = "https://prometheus.localhost/api/v1/query_range?" + urllib.parse.urlencode(
        {"query": q, "start": start.timestamp(), "end": end.timestamp(), "step": step})
    with urllib.request.urlopen(url, context=CTX) as r:
        return json.load(r)["data"]["result"]


def label(metric):
    m = {k: v for k, v in metric.items() if k not in ("__name__", "job", "instance")}
    return ", ".join(f"{k}={v}" for k, v in sorted(m.items())) or "value"


def esc(s):
    return s.replace("&", "&amp;").replace("<", "&lt;").replace(">", "&gt;")


def main():
    out, start, end, title, *panels = sys.argv[1:]
    start, end = parse(start), parse(end)
    span = (end - start).total_seconds()
    step = max(5, int(span / 240))
    marks = []
    for m in filter(None, os.environ.get("MARKS", "").split(",")):
        t, name = m.split("=")
        marks.append((dt.datetime.combine(start.date(), dt.time.fromisoformat(t), dt.timezone.utc), name))

    W, PH, L, R, T = 900, 200, 70, 20, 40
    H = T + len(panels) * (PH + 60) + 10
    svg = [f'<svg xmlns="http://www.w3.org/2000/svg" width="{W}" height="{H}" font-family="sans-serif" font-size="11">',
           f'<rect width="{W}" height="{H}" fill="white"/>',
           f'<text x="{L}" y="22" font-size="15" font-weight="bold">{esc(title)}</text>']
    for i, p in enumerate(panels):
        ptitle, q = p.split("|", 1)
        series = query(q, start, end, step)
        top = T + i * (PH + 60) + 20
        pts = [(float(t), float(v)) for s in series for t, v in s["values"] if v not in ("NaN", "+Inf", "-Inf")]
        vmax = max([v for _, v in pts] + [1e-9]) * 1.1
        x = lambda t: L + (t - start.timestamp()) / span * (W - L - R)
        y = lambda v: top + PH - v / vmax * PH
        svg.append(f'<text x="{L}" y="{top - 6}" font-size="12" font-weight="bold">{esc(ptitle)}</text>')
        svg.append(f'<rect x="{L}" y="{top}" width="{W - L - R}" height="{PH}" fill="none" stroke="#ccc"/>')
        for k in range(5):
            v = vmax * k / 4
            svg.append(f'<text x="{L - 6}" y="{y(v) + 4:.1f}" text-anchor="end" fill="#555">{v:.3g}</text>')
            svg.append(f'<line x1="{L}" x2="{W - R}" y1="{y(v):.1f}" y2="{y(v):.1f}" stroke="#eee"/>')
        for k in range(7):
            t = start.timestamp() + span * k / 6
            svg.append(f'<text x="{x(t):.1f}" y="{top + PH + 14}" text-anchor="middle" fill="#555">'
                       f'{dt.datetime.fromtimestamp(t, dt.timezone.utc):%H:%M:%S}</text>')
        for n, (t, name) in enumerate(marks):
            svg.append(f'<line x1="{x(t.timestamp()):.1f}" x2="{x(t.timestamp()):.1f}" y1="{top}" y2="{top + PH}" stroke="#000" stroke-dasharray="4 3"/>')
            svg.append(f'<text x="{x(t.timestamp()) + 3:.1f}" y="{top + 12 + 12 * n}">{esc(name)}</text>')
        for j, s in enumerate(series):
            c = COLORS[j % len(COLORS)]
            # A gap in the data stays a gap: a line across it would draw values nobody measured.
            runs, prev = [[]], None
            for t, v in s["values"]:
                if v in ("NaN", "+Inf", "-Inf"):
                    continue
                if prev is not None and float(t) - prev > 2 * step:
                    runs.append([])
                runs[-1].append(f"{x(float(t)):.1f},{y(float(v)):.1f}")
                prev = float(t)
            for run in runs:
                if run:
                    svg.append(f'<polyline fill="none" stroke="{c}" stroke-width="1.6" points="{" ".join(run)}"/>')
            svg.append(f'<text x="{L + 8 + (j % 3) * 270}" y="{top + PH + 30 + (j // 3) * 13}" fill="{c}">■ {esc(label(s["metric"]))}</text>')
        if not series:
            svg.append(f'<text x="{L + 10}" y="{top + PH / 2}" fill="#999">no data</text>')
    svg.append("</svg>")
    open(out, "w").write("\n".join(svg))
    print(out)


if __name__ == "__main__":
    main()
