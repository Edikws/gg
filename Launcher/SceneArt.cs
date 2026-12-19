using System;
using System.Drawing;
using System.Drawing.Drawing2D;
using System.IO;
using System.Reflection;

namespace TBClientLauncher
{
    // One immutable contact sheet embedded by the publisher; no images from game servers.
    internal sealed class SceneArt : IDisposable
    {
        private readonly Bitmap image;
        public SceneArt()
        {
            using (Stream data = Assembly.GetExecutingAssembly().GetManifestResourceStream("TBClient.Scenes"))
            using (Image sheet = Image.FromStream(data))
            {
                if (sheet.Width != 1774 || sheet.Height != 887) throw new InvalidDataException("Неверный размер иллюстраций.");
                image = new Bitmap(sheet);
            }
        }
        public void Dispose() { image.Dispose(); }

        public static int Scene(string map, int fallback)
        {
            map=(map ?? "").ToLowerInvariant();
            if (map.Contains("xmas") || map.Contains("christmas") || map.Contains("newyear")) return 1;
            if (map.Contains("snow") || map.Contains("winter") || map.Contains("ice")) return 0;
            if (map.StartsWith("zm_") || map.Contains("nuke") || map.Contains("industrial")) return 2;
            if (map.Contains("dust") || map.Contains("inferno") || map.Contains("italy")) return 3;
            return fallback % 4;
        }

        public void Draw(Graphics g, int scene, Rectangle area)
        {
            int x=(scene%2==0 ? 6 : 895), y=(scene<2 ? 18 : 461);
            int w=Math.Min(872,402*area.Width/area.Height), h=Math.Min(402,872*area.Height/area.Width);
            var prior=g.InterpolationMode;
            g.InterpolationMode=InterpolationMode.HighQualityBilinear;
            g.DrawImage(image,area,x+(872-w)/2,y+(402-h)/2,w,h,GraphicsUnit.Pixel);
            g.InterpolationMode=prior;
        }
    }
}
