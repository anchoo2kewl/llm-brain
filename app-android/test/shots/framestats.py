"""One line of measure.sh's report, from `dumpsys gfxinfo PKG framestats`.

Frames, janky % and the 50th, 90th and 99th percentile frame times: Android's own summary of every frame since the
reset ("Janky frames" uses Android's deadline rule). On an emulator the wait for the screen (SwapBuffers to
FrameCompleted) is most of each frame, the same for every app. App work: SwapBuffers - HandleInputStart (input,
layout, draw and the GPU commands of the app's threads), from the table of the last 120 frames. A web view does more
work in its own renderer process, which this does not count.
Usage: framestats.py SIZE FILE
"""
import re
import sys


def pct(values, p):
    if not values:
        return 0.0
    values = sorted(values)
    return values[min(len(values) - 1, int(len(values) * p / 100))]


def main():
    size, path = sys.argv[1], sys.argv[2]
    text = open(path, encoding="utf-8", errors="replace").read()

    def first(pattern):
        m = re.search(pattern, text)
        return m.group(1) if m else "?"

    total = first(r"Total frames rendered: (\d+)")
    janky = first(r"Janky frames: \d+ \(([\d.]+)%\)")
    p50, p90, p99 = (first(rf"{n}th percentile: (\d+)ms") for n in (50, 90, 99))

    work, header = [], None
    for line in text.splitlines():
        line = line.strip().rstrip(",")
        if line.startswith("Flags,"):
            header = line.split(",")
            continue
        if line.startswith("---"):  # ---PROFILEDATA--- starts and ends each table
            header = None
            continue
        if not header or not line[:1].isdigit():
            continue
        row = dict(zip(header, line.split(",")))
        try:
            if int(row["Flags"]) != 0:
                continue
            start, swap = int(row["HandleInputStart"]), int(row["SwapBuffers"])
        except (KeyError, ValueError):
            continue
        if start > 0 and swap > start:
            work.append((swap - start) / 1e6)
    print(f"{size:8} {total:>6}  {janky:>6}  {p50:>5} {p90:>5} {p99:>5}"
          f"  {pct(work, 50):.1f}/{pct(work, 90):.1f} ({len(work)})")


main()
