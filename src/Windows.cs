using System;
using System.Collections.Generic;
using System.Drawing;
using System.Drawing.Drawing2D;
using System.Drawing.Imaging;
using System.Runtime.InteropServices;

// A window of the game's interface, cut out of the picture and brought to the size of the unscaled interface
public sealed class GameWindow : IDisposable {
    public string Name;             // user, ship, minimap, log or null
    public Rectangle Bounds;        // in the picture
    public bool Complete;           // false = another window covers the bottom or right edge
    public double Scale;            // of the interface
    public double Score;            // similarity of the title icon, 1 = identical
    public Bitmap Crop;
    public void Dispose() { if (Crop != null) Crop.Dispose(); }
}

// A slot of the hotbar that shows a count
public sealed class HotbarSlot {
    public int Bar, Number;         // from top to bottom and from left to right, starting with 1
    public long Count;
    public bool Active;             // yellow frame
    public bool Dimmed;             // recharging, or the game has faded the hotbar
    public string Item;             // name of the icon or null
    public string[] Rows;           // the icon in the format of ammo.json
}

// Finds the windows by their frame and the values in them by their icons. Positions, sizes and language do not matter.
public static class DoWindows {
    sealed class Icon { public string Group, Name; public int W, H; public double[] V; public bool[] Off; public double Norm; }
    struct Frame { public Rectangle Area; public bool Complete; }
    struct Run { public int At, From, To; public Run(int at, int from, int to) { At = at; From = from; To = to; } }
    static readonly List<Icon> icons = new List<Icon>();
    const double MinScore = 0.8;
    const int TitleHeight = 25;

    public static void RemoveIcons(string group) { icons.RemoveAll(i => i.Group == group); }
    public static void Clear() { icons.Clear(); bars.Clear(); scaled = false; nextLoose = DateTime.MinValue; }
    public static void AddIcon(string group, string name, string[] rows) {
        Icon c = new Icon { Group = group, Name = name, W = rows[0].Length, H = rows.Length };
        c.V = new double[c.W * c.H];
        c.Off = new bool[c.V.Length];               // "." = background, does not count
        double mean = 0; int n = 0;
        for (int i = 0; i < c.V.Length; i++) {
            char q = rows[i / c.W][i % c.W];
            if (q == '.') c.Off[i] = true; else { mean += c.V[i] = Convert.ToInt32(q.ToString(), 16); n++; }
        }
        mean /= n;
        for (int i = 0; i < c.V.Length; i++) if (!c.Off[i]) { c.V[i] -= mean; c.Norm += c.V[i] * c.V[i]; }
        icons.Add(c);
    }

    // Title icons are compared by brightness, the orange icons of the values by their colour
    static double[,] Plane(Bitmap b, bool warm) {
        BitmapData d = b.LockBits(new Rectangle(0, 0, b.Width, b.Height), ImageLockMode.ReadOnly, PixelFormat.Format32bppArgb);
        byte[] p = new byte[d.Stride * b.Height];
        Marshal.Copy(d.Scan0, p, 0, p.Length);
        b.UnlockBits(d);
        double[,] v = new double[b.Width, b.Height];
        for (int y = 0; y < b.Height; y++) for (int x = 0; x < b.Width; x++) {
            int i = y * d.Stride + x * 4;
            v[x, y] = warm ? Math.Max(0, p[i + 2] - p[i]) : (p[i] * 29 + p[i + 1] * 150 + p[i + 2] * 77) >> 8;
        }
        return v;
    }

    // Normalised cross-correlation, independent of brightness and contrast
    static double Match(double[,] v, Icon c, int left, int top, int flat = 400) {
        if (left < 0 || top < 0 || left + c.W > v.GetLength(0) || top + c.H > v.GetLength(1)) return 0;
        double mean = 0, dot = 0, norm = 0;
        for (int y = 0; y < c.H; y++) for (int x = 0; x < c.W; x++) mean += v[left + x, top + y];
        mean /= c.V.Length;
        for (int y = 0; y < c.H; y++) for (int x = 0; x < c.W; x++) {
            double q = v[left + x, top + y] - mean;
            dot += q * c.V[y * c.W + x]; norm += q * q;
        }
        if (norm < flat * c.V.Length) return 0;       // flat area
        return dot / Math.Sqrt(norm * c.Norm);
    }

    // The frames have one exact colour. It only gets mixed with the surroundings if the interface is scaled.
    static bool IsFrame(byte[] p, int i, bool loose) {
        int b = p[i], g = p[i + 1], r = p[i + 2];
        if (!loose) return r >= 26 && r <= 54 && g >= 102 && g <= 130 && b >= 128 && b <= 156;
        return b - r > 45 && g - r > 30 && b >= g && b > 70 && b < 190;
    }

    // Symbol of a clan station on the minimap, wherever it is: 0xRRGGBB = its colour, -1 = none visible
    public static int FindStation(GameWindow window) {
        Icon c = icons.Find(i => i.Group == "station");
        Bitmap b = window.Crop;
        BitmapData d = b.LockBits(new Rectangle(0, 0, b.Width, b.Height), ImageLockMode.ReadOnly, PixelFormat.Format32bppArgb);
        byte[] p = new byte[d.Stride * b.Height];
        Marshal.Copy(d.Scan0, p, 0, p.Length);
        b.UnlockBits(d);
        // the brightest channel, so that the symbol looks the same in every colour
        int[] v = new int[b.Width * b.Height];
        for (int y = 0; y < b.Height; y++) for (int x = 0; x < b.Width; x++) { int i = y * d.Stride + x * 4; v[y * b.Width + x] = Math.Max(p[i], Math.Max(p[i + 1], p[i + 2])); }
        double best = MinScore; int left = -1, top = 0;
        for (int y = 45; y + c.H <= b.Height; y++) for (int x = 8; x + c.W <= b.Width; x++) {
            // quick test: the four parts of the symbol are brighter than the bar in the middle and the outline
            int w = b.Width, o = y * w + x, dark = Math.Max(v[o + 7 * w + 6], Math.Max(v[o + 7 * w], v[o + 7 * w + 12])) + 25;
            int q1 = v[o + 4 * w + 5], q2 = v[o + 9 * w + 5], q3 = v[o + 7 * w + 2], q4 = v[o + 7 * w + 10];
            int low = Math.Min(Math.Min(q1, q2), Math.Min(q3, q4)), high = Math.Max(Math.Max(q1, q2), Math.Max(q3, q4));
            if (low < dark || low * 10 < high * 6) continue;
            double mean = 0, dot = 0, norm = 0; int n = 0;
            for (int i = 0; i < c.V.Length; i++) if (!c.Off[i]) { mean += v[o + i / c.W * b.Width + i % c.W]; n++; }
            mean /= n;
            for (int i = 0; i < c.V.Length; i++) if (!c.Off[i]) { double q = v[o + i / c.W * b.Width + i % c.W] - mean; dot += q * c.V[i]; norm += q * q; }
            if (norm < 400 * n) continue;
            double s = dot / Math.Sqrt(norm * c.Norm);
            if (s > best) { best = s; left = x; top = y; }
        }
        if (left < 0) return -1;
        int[] sum = new int[3]; int lit = 0;
        for (int i = 0; i < c.V.Length; i++) if (!c.Off[i] && c.V[i] > 0) {
            int at = (top + i / c.W) * d.Stride + (left + i % c.W) * 4;
            for (int k = 0; k < 3; k++) sum[k] += p[at + k];
            lit++;
        }
        return sum[2] / lit << 16 | sum[1] / lit << 8 | sum[0] / lit;
    }

    // --- Hotbar: slots of 38x38 pixels, the count in a pixel font of 3x5 with one exact colour. No text recognition needed.
    const int SlotSize = 38, SlotStep = 39, IconX = 2, IconY = 7, IconW = 34, IconH = 22;
    static readonly int[] glyphs = { 0x7B6F, 0x1E49, 0x73E7, 0x73CF, 0x5BC9, 0x79CF, 0x49EF, 0x7249, 0x7BEF, 0x7BCF };       // digits 0 to 9, 15 pixels each
    static readonly Dictionary<int, Point> bars = new Dictionary<int, Point>();

    static bool IsSlotFrame(byte[] p, int i, out bool active) {
        int b = p[i], g = p[i + 1], r = p[i + 2];
        // yellow or blue, both also faded. The count in the slot has to be readable as well, so this may be generous
        active = r >= 110 && r <= 225 && g >= 110 && g <= 208 && b >= 80 && b <= 130 && g - b >= 18 && r - b >= 5;
        return active || r >= 26 && r <= 60 && g >= 76 && g <= 130 && b >= 96 && b <= 156 && b - r >= 50 && g - r >= 36;
    }

    static bool IsSlot(byte[] p, int stride, int x, int y, out bool active) {
        bool other;
        if (!IsSlotFrame(p, (y + 1) * stride + x * 4, out active)) return false;
        for (int k = SlotSize - 4; k > 0; k -= 3)          // without the rounded corners
            if (!IsSlotFrame(p, y * stride + (x + k) * 4, out other) || !IsSlotFrame(p, (y + k) * stride + x * 4, out other) ||
                !IsSlotFrame(p, (y + SlotSize - 1) * stride + (x + k) * 4, out other) || !IsSlotFrame(p, (y + k) * stride + (x + SlotSize - 1) * 4, out other)) return false;
        return true;
    }

    // -1 = no count or not readable
    static long ReadCount(byte[] p, int stride, int x, int y, out bool dimmed) {
        long value = -1; dimmed = false;
        for (int n = 0; n < 7; n++) {
            int seen = 0;
            for (int k = 0; k < 15; k++) {
                int i = (y + 30 + k / 3) * stride + (x + 2 + n * 5 + k % 3) * 4;
                int b = p[i], g = p[i + 1], r = p[i + 2];
                bool on = Math.Abs(r - 88) <= 10 && Math.Abs(g - 123) <= 10 && Math.Abs(b - 189) <= 10;
                if (!on && b >= 105 && b <= 150 && g >= 72 && g <= 112 && r >= 50 && r <= 88 && b - r >= 44 && g - r >= 12) on = dimmed = true;
                seen = seen << 1 | (on ? 1 : 0);
            }
            if (seen == 0) break;
            int digit = Array.IndexOf(glyphs, seen);
            if (digit < 0) return -1;
            value = (value < 0 ? 0 : value * 10) + digit;
        }
        return value;
    }

    public static List<HotbarSlot> FindHotbar(Bitmap shot) {
        int w = shot.Width, h = shot.Height;
        BitmapData d = shot.LockBits(new Rectangle(0, 0, w, h), ImageLockMode.ReadOnly, PixelFormat.Format32bppArgb);
        byte[] p = new byte[d.Stride * h];
        Marshal.Copy(d.Scan0, p, 0, p.Length);
        shot.UnlockBits(d);
        // left end and number of slots of each bar
        List<Rectangle> rows = new List<Rectangle>();
        for (int y = 0; y + SlotSize <= h; y++) for (int x = 0; x + SlotSize <= w; x++) {
            bool active;
            if (!IsSlot(p, d.Stride, x, y, out active)) continue;
            int at = rows.FindIndex(r => r.Y == y && (x - r.X) % SlotStep == 0 && x - r.X < 10 * SlotStep);
            if (at < 0) rows.Add(new Rectangle(x, y, 1, 1)); else rows[at] = new Rectangle(rows[at].X, y, (x - rows[at].X) / SlotStep + 1, 1);
            x += SlotSize - 1;
        }
        List<HotbarSlot> slots = new List<HotbarSlot>();
        double[,] v = new double[IconW, IconH];
        int bar = 0;
        foreach (Rectangle row in rows) {
            // the first slot can be dimmed for a while after use, then the bar still starts where it did before
            int start = row.X; Point old;
            if (bars.TryGetValue(row.Y, out old) && old.X < start && (start - old.X) % SlotStep == 0 && start - old.X + row.Width * SlotStep <= 10 * SlotStep) start = old.X;
            bool any = false;
            for (int n = 0; n < 10 && start + n * SlotStep + SlotSize <= w; n++) {
                int x = start + n * SlotStep;
                bool dimmed;
                long count = ReadCount(p, d.Stride, x, row.Y, out dimmed);
                if (count < 0) continue;
                if (!any) { any = true; bar++; bars[row.Y] = new Point(start, row.Y); }
                for (int r = 0; r < IconH; r++) for (int k = 0; k < IconW; k++) {
                    int i = (row.Y + IconY + r) * d.Stride + (x + IconX + k) * 4;
                    v[k, r] = (p[i] * 29 + p[i + 1] * 150 + p[i + 2] * 77) >> 8;
                }
                HotbarSlot s = new HotbarSlot { Bar = bar, Number = n + 1, Count = count, Dimmed = dimmed, Rows = new string[IconH] };
                IsSlotFrame(p, (row.Y + 1) * d.Stride + x * 4, out s.Active);
                double best = 0.8;          // different items stay below 0.6
                foreach (Icon c in icons) {
                    if (c.Group != "ammo") continue;
                    double q = Match(v, c, 0, 0, 60);      // faded icons have little contrast
                    if (q > best) { best = q; s.Item = c.Name; }
                }
                for (int r = 0; r < IconH; r++) { char[] line = new char[IconW]; for (int k = 0; k < IconW; k++) line[k] = "0123456789abcdef"[(int)v[k, r] / 16]; s.Rows[r] = new string(line); }
                slots.Add(s);
            }
        }
        return slots;
    }

    // Outlines of all windows: a line on the left from top to bottom and a line below the title that starts at it
    static List<Frame> FindFrames(Bitmap shot, bool loose) {
        int w = shot.Width, h = shot.Height;
        BitmapData d = shot.LockBits(new Rectangle(0, 0, w, h), ImageLockMode.ReadOnly, PixelFormat.Format32bppArgb);
        byte[] p = new byte[d.Stride * h];
        Marshal.Copy(d.Scan0, p, 0, p.Length);
        shot.UnlockBits(d);
        List<Run> across = new List<Run>(), down = new List<Run>();
        int[] since = new int[w];                               // where the line in each column began, 0 = none
        for (int y = 0; y <= h; y++) {
            int from = -1;
            for (int x = 0, i = y * d.Stride; x < w; x++, i += 4) {
                bool on = y < h && IsFrame(p, i, loose);
                if (on) { if (from < 0) from = x; if (since[x] == 0) since[x] = y + 1; }
                else {
                    if (from >= 0) { if (x - from >= 90) across.Add(new Run(y, from, x - 1)); from = -1; }
                    if (since[x] != 0) { if (y + 1 - since[x] >= 40) down.Add(new Run(x, since[x] - 1, y - 1)); since[x] = 0; }
                }
            }
            if (from >= 0 && w - from >= 90) across.Add(new Run(y, from, w - 1));
        }
        down.Sort((a, b) => a.At != b.At ? a.At.CompareTo(b.At) : a.From.CompareTo(b.From));

        List<Frame> found = new List<Frame>();
        foreach (Run left in down) {
            int line = -1, end = 0, top = left.From - 3;
            foreach (Run r in across) {
                // something of the same colour may touch the window from outside
                if (r.From > left.At + 2 || r.To < left.At + 90) continue;
                if (line < 0 ? r.At >= left.From + 12 && r.At <= left.From + 60 : r.At == line + 1) { line = r.At; end = Math.Max(end, r.To); }
            }
            if (line < 0) continue;
            foreach (Run r in across)
                if (r.At <= left.From && r.At >= left.From - 10 && r.From >= left.At && r.From <= left.At + 12) { top = r.At; break; }
            // the first line below that starts at the same edge is the bottom, another window may follow directly
            int bottom = left.To;
            bool closed = false;
            foreach (Run r in across) if (Math.Abs(r.From - left.At) <= 2 && r.At > line + 12 && r.At <= left.To + 1) { bottom = r.At; closed = true; break; }
            int right = end, best = int.MaxValue;
            foreach (Run r in down)
                if (r.At >= end - 2 && r.At <= end + 90 && r.From >= line - 3 && r.From <= line + 30 && r.From < bottom && r.At < best) best = right = r.At;
            Rectangle area = Rectangle.FromLTRB(left.At, top, right + 1, bottom + 1);
            bool known = false;
            foreach (Frame f in found) if (Math.Abs(f.Area.X - area.X) <= 3 && Math.Abs(f.Area.Y - area.Y) <= 5) known = true;
            if (!known) found.Add(new Frame { Area = area, Complete = closed && best < int.MaxValue });
        }
        return found;
    }

    static Bitmap Normalise(Bitmap shot, Rectangle area, double scale) {
        Bitmap b = new Bitmap(Math.Max(1, (int)Math.Round(area.Width / scale)), Math.Max(1, (int)Math.Round(area.Height / scale)), PixelFormat.Format32bppArgb);
        using (Graphics g = Graphics.FromImage(b)) {
            if (scale == 1) g.InterpolationMode = InterpolationMode.NearestNeighbor;
            else g.InterpolationMode = InterpolationMode.HighQualityBicubic;
            g.PixelOffsetMode = PixelOffsetMode.HighQuality;
            g.DrawImage(shot, new Rectangle(0, 0, b.Width, b.Height), area, GraphicsUnit.Pixel);
        }
        return b;
    }

    // Best match of a title icon in the upper left corner of the window
    static string Title(Bitmap crop, out double score) {
        score = 0; string name = null;
        using (Bitmap corner = crop.Clone(new Rectangle(0, 0, Math.Min(40, crop.Width), Math.Min(34, crop.Height)), PixelFormat.Format32bppArgb)) {
            double[,] v = Plane(corner, false);
            foreach (Icon c in icons) {
                if (c.Group != "title") continue;
                for (int y = 0; y <= 10; y++) for (int x = 1; x <= 12; x++) {
                    double s = Match(v, c, x, y);
                    if (s > score) { score = s; name = c.Name; }
                }
            }
        }
        return name;
    }

    static bool scaled;
    static DateTime nextLoose = DateTime.MinValue;

    // All windows whose frame is visible. Those without a known title icon have no name.
    public static List<GameWindow> Find(Bitmap shot) {
        List<GameWindow> windows = Find(shot, scaled);
        if (windows.Exists(w => w.Name != null)) return windows;
        // Nothing there, or is the interface scaled? The other search finds many false frames in colourful space, so not every time
        if (!scaled && DateTime.UtcNow < nextLoose) return windows;
        nextLoose = DateTime.UtcNow.AddSeconds(10);
        foreach (GameWindow w in windows) w.Dispose();
        windows = Find(shot, !scaled);
        if (windows.Exists(w => w.Name != null)) scaled = !scaled;
        return windows;
    }

    static List<GameWindow> Find(Bitmap shot, bool loose) {
        List<GameWindow> windows = new List<GameWindow>();
        foreach (Frame frame in FindFrames(shot, loose)) {
            Rectangle area = frame.Area;
            GameWindow w = new GameWindow { Bounds = area, Complete = frame.Complete, Scale = 1 };
            // the unscaled interface first, then what the height of the title bar suggests
            double guess = TitleBar(shot, area) / (double)TitleHeight;
            foreach (double scale in new[] { 1, guess, guess * 0.96, guess * 1.04, guess * 0.92, guess * 1.08 }) {
                if (scale < 0.5 || scale > 4) continue;
                double score;
                Bitmap crop = Normalise(shot, area, scale);
                string name = Title(crop, out score);
                if (score > w.Score || w.Crop == null) { if (w.Crop != null) w.Crop.Dispose(); w.Crop = crop; w.Score = score; w.Scale = scale; w.Name = score >= MinScore ? name : null; }
                else crop.Dispose();
                if (scale == 1 && (w.Score >= 0.9 || Math.Abs(guess - 1) < 0.07)) break;
            }
            // similar icons exist in other windows, only the best one counts
            foreach (GameWindow other in windows)
                if (w.Name != null && other.Name == w.Name) { if (other.Score >= w.Score) w.Name = null; else other.Name = null; }
            windows.Add(w);
        }
        return windows;
    }

    static int TitleBar(Bitmap shot, Rectangle area) {
        // the line below the title is the first long one in the left part of the window
        int x1 = area.X + 1, last = 0;
        for (int y = 10; y < Math.Min(area.Height, 110); y++) {
            bool line = true;
            for (int x = x1; x < x1 + 80 && line; x += 4) {
                Color c = shot.GetPixel(Math.Min(x, shot.Width - 1), area.Y + y);
                line = c.B - c.R > 45 && c.G - c.R > 30 && c.B > 70;
            }
            if (line) last = y; else if (last > 0) break;
        }
        return last;
    }

    // Middle of each value icon in a window. Icons that are covered or not shown are missing.
    public static Dictionary<string, Point> FindIcons(GameWindow window, IDictionary<string, Point> before) {
        Dictionary<string, Point> found = new Dictionary<string, Point>();
        double[,] v = Plane(window.Crop, true);
        foreach (Icon c in icons) {
            if (c.Group != window.Name) continue;
            Point at;
            // usually still in the same place
            if (before != null && before.TryGetValue(c.Name, out at) && Match(v, c, at.X - c.W / 2, at.Y - c.H / 2) >= MinScore) { found[c.Name] = at; continue; }
            double best = MinScore;
            for (int y = 0; y + c.H <= v.GetLength(1); y++) for (int x = 0; x + c.W <= v.GetLength(0); x++) {
                double s = Match(v, c, x, y);
                if (s > best) { best = s; found[c.Name] = new Point(x + c.W / 2, y + c.H / 2); }
            }
        }
        return found;
    }
}
