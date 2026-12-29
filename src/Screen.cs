using System;
using System.Collections.Generic;
using System.Drawing;
using System.Drawing.Drawing2D;
using System.Drawing.Imaging;
using System.Runtime.InteropServices;

// Takes pictures of the game window and prepares parts of them for text recognition. Never sends input.
public static class DoScreen {
    [StructLayout(LayoutKind.Sequential)] struct RECT { public int Left, Top, Right, Bottom; }
    [DllImport("user32.dll")] public static extern bool SetProcessDPIAware();
    [DllImport("user32.dll")] public static extern bool IsIconic(IntPtr h);
    [DllImport("user32.dll")] static extern bool GetClientRect(IntPtr h, out RECT r);
    [DllImport("user32.dll")] static extern bool PrintWindow(IntPtr h, IntPtr dc, uint flags);

    // Works while other windows cover the game, but not while it is minimized
    public static Bitmap Capture(IntPtr h) {
        RECT r;
        if (!GetClientRect(h, out r) || r.Right < 1 || r.Bottom < 1) return null;
        Bitmap b = new Bitmap(r.Right, r.Bottom, PixelFormat.Format32bppArgb);
        bool ok;
        using (Graphics g = Graphics.FromImage(b)) {
            IntPtr dc = g.GetHdc();
            ok = PrintWindow(h, dc, 3);     // client area only, including GPU content
            g.ReleaseHdc(dc);
        }
        if (!ok) { b.Dispose(); return null; }
        return b;
    }

    static byte[] Pixels(Bitmap b, out int stride) {
        BitmapData d = b.LockBits(new Rectangle(0, 0, b.Width, b.Height), ImageLockMode.ReadOnly, PixelFormat.Format32bppArgb);
        stride = d.Stride;
        byte[] p = new byte[stride * b.Height];
        Marshal.Copy(d.Scan0, p, 0, p.Length);
        b.UnlockBits(d);
        return p;
    }

    public static Bitmap Cut(Bitmap src, Rectangle area, int scale) {
        area.Intersect(new Rectangle(0, 0, src.Width, src.Height));
        if (area.Width < 8 || area.Height < 8) return null;
        Bitmap b = new Bitmap(area.Width * scale, area.Height * scale, PixelFormat.Format32bppArgb);
        using (Graphics g = Graphics.FromImage(b)) {
            g.InterpolationMode = InterpolationMode.HighQualityBicubic;
            g.PixelOffsetMode = PixelOffsetMode.HighQuality;
            g.DrawImage(src, new Rectangle(0, 0, b.Width, b.Height), area, GraphicsUnit.Pixel);
        }
        return b;
    }

    // Keeps only (nearly) white text, for the messages the game shows at the top of the picture. Dark on white, with a margin.
    public static Bitmap WhiteText(Bitmap src, Rectangle area, int scale) {
        using (Bitmap cut = Cut(src, area, scale)) {
            if (cut == null) return null;
            int stride; byte[] p = Pixels(cut, out stride);
            Bitmap b = new Bitmap(cut.Width, cut.Height + 40 * scale, PixelFormat.Format32bppArgb);
            BitmapData d = b.LockBits(new Rectangle(0, 0, b.Width, b.Height), ImageLockMode.WriteOnly, PixelFormat.Format32bppArgb);
            byte[] q = new byte[d.Stride * b.Height];
            for (int i = 0; i < q.Length; i++) q[i] = 255;
            for (int i = 0, o = 20 * scale * d.Stride; i < p.Length; i += 4) {
                int v = 255 - (Math.Min(p[i], Math.Min(p[i + 1], p[i + 2])) - 140) * 255 / 70;
                q[o + i] = q[o + i + 1] = q[o + i + 2] = (byte)Math.Max(0, Math.Min(255, v));
            }
            Marshal.Copy(q, 0, d.Scan0, q.Length);
            b.UnlockBits(d);
            return b;
        }
    }

    // Keeps thin bright strokes of any colour: whatever is clearly brighter than its surroundings. Dark on white.
    // For text straight on the map, where the background can be anything.
    public static Bitmap BrightText(Bitmap src) {
        int stride; byte[] p = Pixels(src, out stride);
        int w = src.Width, h = src.Height, reach = 7;
        int[] v = new int[w * h];
        long[] sum = new long[(w + 1) * (h + 1)];
        for (int y = 0; y < h; y++) {
            long line = 0;
            for (int x = 0; x < w; x++) {
                int i = y * stride + x * 4;
                line += v[y * w + x] = Math.Max(p[i], Math.Max(p[i + 1], p[i + 2]));
                sum[(y + 1) * (w + 1) + x + 1] = sum[y * (w + 1) + x + 1] + line;
            }
        }
        Bitmap b = new Bitmap(w, h, PixelFormat.Format32bppArgb);
        BitmapData d = b.LockBits(new Rectangle(0, 0, w, h), ImageLockMode.WriteOnly, PixelFormat.Format32bppArgb);
        byte[] q = new byte[d.Stride * h];
        for (int y = 0; y < h; y++) for (int x = 0; x < w; x++) {
            int l = Math.Max(0, x - reach), r = Math.Min(w, x + reach + 1), t = Math.Max(0, y - reach), u = Math.Min(h, y + reach + 1);
            long mean = (sum[u * (w + 1) + r] - sum[t * (w + 1) + r] - sum[u * (w + 1) + l] + sum[t * (w + 1) + l]) / ((r - l) * (u - t));
            int ink = v[y * w + x] < 120 ? 0 : (int)Math.Max(0, Math.Min(255, (v[y * w + x] - mean - 25) * 3));
            int o = y * d.Stride + x * 4;
            q[o] = q[o + 1] = q[o + 2] = (byte)(255 - ink); q[o + 3] = 255;
        }
        Marshal.Copy(q, 0, d.Scan0, q.Length);
        b.UnlockBits(d);
        return b;
    }

    static bool Empty(bool[,] ink, int x, int top, int end) {
        for (int y = top; y < end; y++) if (ink[x, y]) return false;
        return true;
    }

    // One line with a short number: dark on white, commas removed and written three times side by side, so that three
    // equal readings confirm each other. digits = number of digits seen, cell = distance between the copies.
    // Windows does not recognise single digits, those are written close together as one number (1 becomes 111).
    public static Bitmap NumberRow(Bitmap src, Rectangle area, int scale, out int digits, out int cell) {
        digits = cell = 0;
        using (Bitmap cut = Cut(src, area, scale)) {
            if (cut == null) return null;
            int w = cut.Width, h = cut.Height, stride;
            byte[] p = Pixels(cut, out stride);
            bool[,] ink = new bool[w, h];
            int[] rowInk = new int[h];
            for (int y = 0; y < h; y++) for (int x = 0; x < w; x++) {
                int i = y * stride + x * 4;
                int v = 255 - ((p[i] * 29 + p[i + 1] * 150 + p[i + 2] * 77 >> 8) - 90) * 255 / 110;
                v = Math.Max(0, Math.Min(255, v));
                cut.SetPixel(x, y, Color.FromArgb(v, v, v));
                if (v < 128) { ink[x, y] = true; rowInk[y]++; }
            }
            // the tallest block of rows with ink is the number
            int top = 0, end = 0;
            for (int y = 0; y < h; y++) {
                if (rowInk[y] == 0) continue;
                int e = y; while (e < h && rowInk[e] > 0) e++;
                if (e - y > end - top) { top = y; end = e; }
                y = e;
            }
            int rh = end - top;
            if (rh < 6 * scale) return null;
            int last = -1;
            using (Bitmap one = new Bitmap(w + 80, rh + 80)) {
                using (Graphics g = Graphics.FromImage(one)) {
                    g.Clear(Color.White);
                    g.DrawImage(cut, new Rectangle(40, 40, w, rh), new Rectangle(0, top, w, rh), GraphicsUnit.Pixel);
                    for (int x = 0; x < w; ) {
                        int x2 = x, high = h;
                        while (x2 < w) {
                            bool any = false;
                            for (int y = top; y < end; y++) if (ink[x2, y]) { any = true; if (y < high) high = y; }
                            if (!any) break;
                            x2++;
                        }
                        if (x2 > x) {
                            if (high > top + rh / 2) g.FillRectangle(Brushes.White, 39 + x, 38, x2 - x + 2, rh + 4);
                            else { last = x2; digits++; }
                        }
                        x = x2 + 1;
                    }
                }
                if (last < 0) return null;
                int start = 0;
                while (Empty(ink, start, top, end)) start++;
                cell = digits == 1 ? last - start + 2 * scale : last + 34;
                Bitmap three = new Bitmap(80 + 3 * cell, one.Height);
                using (Graphics g = Graphics.FromImage(three)) {
                    g.Clear(Color.White);
                    for (int k = 0; k < 3; k++)
                        g.DrawImage(one, new Rectangle(40 + k * cell, 0, last - start + 4, one.Height), new Rectangle(38 + start, 0, last - start + 4, one.Height), GraphicsUnit.Pixel);
                }
                return three;
            }
        }
    }

    // Fill level of a segmented bar in percent: lit segments are coloured, empty ones grey. -1 = no readable bar here.
    public static int BarPercent(Bitmap src, Rectangle area) {
        using (Bitmap cut = Cut(src, area, 1)) {
            if (cut == null || cut.Width != area.Width) return -1;
            int stride, segments = 0, lastLit = -1, first = -1, last = -1;
            byte[] p = Pixels(cut, out stride);
            for (int x = 0; x < cut.Width; x++) {
                int light = 0, colour = 0;
                for (int y = 2; y < cut.Height - 2; y++) {
                    int i = y * stride + x * 4;
                    int max = Math.Max(p[i], Math.Max(p[i + 1], p[i + 2])), min = Math.Min(p[i], Math.Min(p[i + 1], p[i + 2]));
                    light += max; colour += max - min;
                }
                light /= cut.Height - 4; colour /= cut.Height - 4;
                if (light < 65) continue;      // gap between two segments
                segments++;
                if (first < 0) first = x;
                last = x;
                if (colour >= 40) lastLit = x;
            }
            // covered by another window or dimmed by a dialog
            if (segments < cut.Width * 0.4 || first > 6 || last < cut.Width - 8) return -1;
            if (lastLit < 0) return 0;
            if (lastLit >= last - 1) return 100;      // the last column is often only half lit
            return (int)Math.Round(100.0 * (lastLit - first + 1) / (last - first + 1));
        }
    }

    // How many pixels have (almost) exactly this colour
    public static int CountColour(Bitmap src, Rectangle area, int red, int green, int blue) {
        using (Bitmap cut = Cut(src, area, 1)) {
            if (cut == null) return 0;
            int stride, n = 0; byte[] p = Pixels(cut, out stride);
            for (int i = 0; i < p.Length; i += 4) if (Math.Abs(p[i + 2] - red) <= 4 && Math.Abs(p[i + 1] - green) <= 4 && Math.Abs(p[i] - blue) <= 4) n++;
            return n;
        }
    }

    // Coarse fingerprint of the whole picture: if it stays the same for long, the game hangs
    public static long Fingerprint(Bitmap b) {
        int stride;
        byte[] p = Pixels(b, out stride);
        long h = 17;
        for (int y = 0; y < b.Height; y += 5) for (int x = 0; x < b.Width; x += 5)
            h = unchecked(h * 31 + (BitConverter.ToInt32(p, y * stride + x * 4) & 0xF8F8F8));
        return h;
    }
}
