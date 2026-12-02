"""One line of measure.sh's report, from `dumpsys gfxinfo PKG framestats`.

Frames, janky % and the 50th, 90th and 99th percentile frame times: Android's own summary of every frame since the
reset ("Janky frames" uses Android's deadline rule). On an emulator the wait for the screen (SwapBuffers to
FrameCompleted) is most of each frame, the same for every app, so the stages show the app's own cost. From the table
of the last 120 frames: work (HandleInputStart to SwapBuffers: input, layout, draw and the GPU commands of the app's
threads), draw (DrawStart to SyncQueued: the UI thread records the display list) and issue (IssueDrawCommandsStart
to SwapBuffers: the render thread sends the commands to the GPU). Then Android's count of slow issue frames and its
90th GPU percentile. A web view does more work in its own renderer process, which this does not count.
Usage: framestats.py SIZE PHASE FILE
"""
import re
import sys


def pct(values, p):
    if not values:
        return 0.0
    values = sorted(values)
    return values[min(len(values) - 1, int(len(values) * p / 100))]


def main():
    size, phase, path = sys.argv[1], sys.argv[2], sys.argv[3]
    text = open(path, encoding="utf-8", errors="replace").read()

    def first(pattern):
        m = re.search(pattern, text)
        return m.group(1) if m else "?"

    total = first(r"Total frames rendered: (\d+)")
    janky = first(r"Janky frames: \d+ \(([\d.]+)%\)")
    p50, p90, p99 = (first(rf"{n}th percentile: (\d+)ms") for n in (50, 90, 99))

    slow_issue = first(r"Number Slow issue draw commands: (\d+)")
    gpu_p90 = first(r"90th gpu percentile: (\d+)ms")

    work, draw, issue, header = [], [], [], None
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
            draw_start, queued = int(row["DrawStart"]), int(row["SyncQueued"])
            issue_start = int(row["IssueDrawCommandsStart"])
        except (KeyError, ValueError):
            continue
        if start > 0 and swap > start:
            work.append((swap - start) / 1e6)
        if draw_start > 0 and queued > draw_start:
            draw.append((queued - draw_start) / 1e6)
        if issue_start > 0 and swap > issue_start:
            issue.append((swap - issue_start) / 1e6)

    def two(values):
        return f"{pct(values, 50):.1f}/{pct(values, 90):.1f}"

    print(f"{size:8} {phase:10} {total:>7}  {janky:>6}  {p50:>5} {p90:>5} {p99:>5}"
          f"  {two(work):>11}  {two(draw):>11}  {two(issue):>13} ({len(work)})  {slow_issue:>10} {gpu_p90:>7}")


main()
