// Compile with Launcher/RadarStyle.cs. No game files, network or GUI needed.
using System;
using System.IO;
using System.Text;

namespace TBClientLauncher
{
    internal static class RadarStyleTests
    {
        private static void Check(bool ok, string message)
        {
            if (!ok) throw new InvalidDataException(message);
        }

        private static void Reject(Action action)
        {
            try { action(); }
            catch (InvalidDataException) { return; }
            catch (IOException) { return; }
            catch (ArgumentOutOfRangeException) { return; }
            throw new Exception("Accepted invalid input.");
        }

        private static void CheckSprite(int style, int slot)
        {
            int size = slot == 0 ? 64 : 128;
            byte[] frame = RadarStyle.Sprite(style, slot);
            Check(RadarStyle.Compatible(frame, slot), "Compatible frame");
            Check(!RadarStyle.Compatible(frame, (slot + 1) % 3), "Wrong frame slot");
            using (var file = new BinaryReader(new MemoryStream(frame)))
            {
                Check(frame.Length == 830 + size * size, "Length");
                Check(Encoding.ASCII.GetString(file.ReadBytes(4)) == "IDSP", "Magic");
                Check(file.ReadInt32() == 2 && file.ReadInt32() == 2, "Version and orientation");
                Check(file.ReadInt32() == (slot == 2 ? 3 : 1), "Texture mode");
                Check(Math.Abs(file.ReadSingle() - Math.Sqrt(size * size / 2)) < .001, "Radius");
                Check(file.ReadInt32() == size && file.ReadInt32() == size, "Dimensions");
                Check(file.ReadInt32() == 1 && file.ReadSingle() == 0 && file.ReadInt32() == 1, "Animation");
                Check(file.ReadUInt16() == 256, "Palette size");
                byte[] colors = file.ReadBytes(768);
                Check(colors[0] == 0 && colors[1] == 0 && colors[2] == 0, "Additive black");
                if (slot == 2) Check(colors[765] == 0 && colors[766] == 0 && colors[767] == 255, "Alpha key");
                Check(file.ReadInt32() == 0, "Single frame");
                Check(file.ReadInt32() == -size / 2 && file.ReadInt32() == size / 2, "Origin");
                Check(file.ReadInt32() == size && file.ReadInt32() == size, "Frame size");
                var pixels = file.ReadBytes(size * size);
                int empty = slot == 2 ? 255 : 0;
                Check(pixels[0] == empty && pixels[pixels.Length - 1] == empty, "Outer margin");
                Check((pixels[size * 4 + 4] == empty) == (style == 1), "Rings versus grid");
                Check(pixels[(size + 1) * (size / 2)] == 1, "Center");
                int accents = 0;
                foreach (byte b in pixels)
                {
                    Check(b <= 6 || b == empty, "Palette index");
                    if (b == 6) accents++;
                }
                Check(accents > 0 && file.BaseStream.Position == frame.Length, "Accent and length");
            }
            frame[0] = 0;
            Check(!RadarStyle.Compatible(frame, slot), "Corrupt header");
        }

        public static int Main()
        {
            const string hud = "4\r\n// radar320 \u00E9\r\nradar\t320 radar320  0 0 64 64 // radar320\r\n" +
                "other 640 xyz 0 0 64 64\nradar 640 radar640 0 0 128 128\r\n" +
                "radaropaque\t640 radaropaque640 0 0 128 128";
            Check(RadarStyle.Current(null) == -1, "Unexpected directory");
            Reject(delegate { RadarStyle.Apply(null, 1); });
            Check(RadarStyle.Render(hud, 0) == hud && RadarStyle.Identify(hud, hud) == 0, "Original");
            for (int style = 1; style <= 2; style++)
            {
                for (int slot = 0; slot < 3; slot++) CheckSprite(style, slot);
                string prefix = style == 1 ? "tbr1" : "tbr2";
                string expected = hud.Replace("320 radar320", "320 " + prefix + "s")
                    .Replace("640 radar640", "640 " + prefix + "l")
                    .Replace("640 radaropaque640", "640 " + prefix + "o");
                string actual = RadarStyle.Render(hud, style);
                Check(actual == expected && RadarStyle.Identify(hud, actual) == style, "Only atlas names");
                Reject(delegate { RadarStyle.Identify(hud, actual + " // manual edit"); });
                Reject(delegate { RadarStyle.Render(actual, style); });
            }
            Reject(delegate { RadarStyle.Render(hud.Replace("640 radar640", "640 other"), 1); });
            Reject(delegate { RadarStyle.Render(hud.Replace("64 64", "63 64"), 2); });
            Reject(delegate { RadarStyle.Render(hud.Replace("radaropaque\t", "unknown\t"), 1); });
            Reject(delegate { RadarStyle.Render(hud + "\nradar 320 radar320 0 0 64 64", 1); });
            Reject(delegate { RadarStyle.Render(hud.Replace("xyz", "tbr1l"), 2); });
            Reject(delegate { RadarStyle.Render(hud, 3); });
            Console.WriteLine("[OK] Classic radar: six IDSP v2 sprites, atlas edits, restore and conflict checks.");
            return 0;
        }
    }
}
