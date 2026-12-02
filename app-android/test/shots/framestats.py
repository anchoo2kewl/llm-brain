"""Frame times from `dumpsys gfxinfo PKG framestats`, as one line of measure.sh's report.

Frame time: FrameCompleted - IntendedVsync, for each frame Android did not mark (Flags 0). Janky: over 16.7 ms.
Input to frame: FrameCompleted - HandleInputStart, for the frames that handled a touch. It is the app's part of the
latency: a web view can draw the change one or more frames later, so for a web view it is a lower bound.
Usage: framestats.py SIZE FILE
"""
import sys


def pct(values, p):
    if not values:
        return 0.0
    values = sorted(values)
    return values[min(len(values) - 1, int(len(values) * p / 100))]


def main():
    size, path = sys.argv[1], sys.argv[2]
    frames, inputs, header = [], [], None
    for line in open(path, encoding="utf-8", errors="replace"):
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
            start, done = int(row["IntendedVsync"]), int(row["FrameCompleted"])
            handled = int(row.get("HandleInputStart", "0"))
        except (KeyError, ValueError):
            continue
        if done <= start:
            continue
        frames.append((done - start) / 1e6)
        if handled > 0:
            inputs.append((done - handled) / 1e6)
    janky = 100.0 * sum(1 for f in frames if f > 16.7) / len(frames) if frames else 0.0
    print(f"{size:8} {len(frames):6d}  {janky:6.1f}  {pct(frames, 50):6.1f} {pct(frames, 90):6.1f} {pct(frames, 99):6.1f}"
          f"  {pct(inputs, 50):.1f}/{pct(inputs, 90):.1f} ({len(inputs)})")


main()
