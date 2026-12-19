// Compile with Launcher/HudSettings.cs only. Uses a private temporary game folder.
using System;
using System.Globalization;
using System.IO;
using System.Text;

namespace TBClientLauncher
{
    internal static class HudSettingsTests
    {
        private static int checks;

        private static void Check(bool condition, string reason)
        {
            if (!condition) throw new Exception(reason);
            ++checks;
        }

        private static void Reject<T>(Action action, string reason) where T : Exception
        {
            try { action(); }
            catch (T) { ++checks; return; }
            throw new Exception(reason);
        }

        private static void CheckCodes()
        {
            var hud = new HudSettings();
            Check(!hud.Enabled && hud.LaunchArguments() == "", "overrides off by default");
            Check(hud.ShareCode() == "TB24-00110-32FA32-DF2908", "stable default code");
            string[] names = { "auto", "extra_small", "small", "medium", "large" };
            for (int shape = 0; shape < 4; ++shape)
            for (int size = 0; size < names.Length; ++size)
            for (int flags = 0; flags < 4; ++flags)
            for (int radar = 0; radar < 3; ++radar)
            {
                hud = new HudSettings {
                    Shape = shape, Size = size, Red = 0, Green = 255, Blue = 16,
                    Translucent = (flags & 1) != 0, Dynamic = (flags & 2) != 0,
                    Radar = radar, Compact = true, Accent = 3
                };
                string code = hud.ShareCode();
                var decoded = HudSettings.ParseCode(code.ToLowerInvariant());
                Check(decoded.Enabled && !decoded.Compact && decoded.Accent == 0, "private choices leaked");
                Check(decoded.ShareCode() == code, "code round trip");
                string expected = String.Format(CultureInfo.InvariantCulture,
                    " +cl_crosshair_type {0} +cl_crosshair_color \"0 255 16\" +cl_crosshair_size {1}" +
                    " +cl_crosshair_translucent {2} +cl_dynamiccrosshair {3} +cl_radartype {4} {5}",
                    shape, names[size], flags & 1, flags >> 1, radar == 1 ? 1 : 0,
                    radar == 2 ? "+hideradar" : "+drawradar");
                Check(decoded.LaunchArguments() == expected, "unexpected arguments");
                hud.Enabled = true;
                Check(hud.ShareCode() == code && hud.LaunchArguments() == expected, "enabled changed code");
            }
            const string known = "TB24-34002-00FF10-0B282F";
            Check(HudSettings.ParseCode(known).Blue == 16, "RGB hex");
            foreach (string bad in new[] { null, "", "+exec", known + "\n", known + ";quit",
                known.Substring(1), "TB24-34002-00FF10-131-0AD365", new string('A', 4096) })
                Reject<FormatException>(() => HudSettings.ParseCode(bad), "accepted malformed code");
            for (int i = 0; i < known.Length; ++i)
            {
                char[] damaged = known.ToCharArray();
                damaged[i] = damaged[i] == '0' ? '1' : '0';
                Reject<FormatException>(() => HudSettings.ParseCode(new string(damaged)), "corrupt code");
            }
        }

        private static void CheckFiles(string root)
        {
            const string channel = "TBClient-Menu-240-v1";
            string marker = Path.Combine(root, "tb-base-240.txt");
            string profile = Path.Combine(root, "tb240-hud.txt");
            string dir = Directory.CreateDirectory(Path.Combine(root, "cstrike")).FullName;
            string cfg = Path.Combine(dir, "config.cfg");
            var hud = HudSettings.ParseCode("TB24-34002-00FF10-0B282F");
            hud.Accent = 3;
            hud.Compact = true;
            Reject<InvalidDataException>(() => hud.Save(root), "missing marker");
            File.WriteAllText(marker, "TBClient-Menu-250-v1");
            Reject<InvalidDataException>(() => hud.Save(root), "other version");
            Check(!File.Exists(profile), "wrong marker created settings");
            File.WriteAllText(marker, channel + "\r\n", Encoding.UTF8);
            Check(!HudSettings.Load(root).Enabled, "new game");
            const string source = "// test\r\ncl_crosshair_type 1\r\nCL_CROSSHAIR_TYPE \"2\"\n" +
                "cl_crosshair_size \"extra_small\"\ncl_crosshair_color \"5 100 255\"\n" +
                "cl_crosshair_translucent 0\ncl_dynamiccrosshair \"0\"\ncl_radartype 1\n" +
                "cl_crosshair_color \"999 0 1\"\ncl_crosshair_size small;quit\n" +
                "bind g \"cl_crosshair_type 3\"\ncl_crosshair_type 3 +exec foo\n" +
                "cl_dynamiccrosshair \"1\";quit\nhideradar;quit\n";
            File.WriteAllText(cfg, source, Encoding.ASCII);
            var fromGame = HudSettings.Load(root);
            Check(!fromGame.Enabled && fromGame.Shape == 2 && fromGame.Size == 1 &&
                fromGame.Red == 5 && fromGame.Green == 100 && fromGame.Blue == 255 &&
                !fromGame.Translucent && !fromGame.Dynamic && fromGame.Radar == 1, "read config");
            Check(!File.Exists(profile) && fromGame.LaunchArguments() == "", "load must not opt in");
            File.AppendAllText(cfg, "hideradar\n");
            Check(HudSettings.Load(root).Radar == 2, "hide radar");
            File.AppendAllText(cfg, "drawradar\n");
            Check(HudSettings.Load(root).Radar == 1, "show radar");
            string original = File.ReadAllText(cfg);
            hud.Save(root);
            string saved = File.ReadAllText(profile);
            Check(saved == "TB24-34002-00FF10-131-0AD365", "private record");
            var copy = HudSettings.Load(root);
            Check(copy.Enabled && copy.Compact && copy.Accent == 3 &&
                copy.ShareCode() == hud.ShareCode(), "first save");
            foreach (var invalid in new[] {
                new HudSettings { Shape = -1 }, new HudSettings { Shape = 4 },
                new HudSettings { Size = -1 }, new HudSettings { Size = 5 },
                new HudSettings { Red = -1 }, new HudSettings { Red = 256 },
                new HudSettings { Green = -1 }, new HudSettings { Green = 256 },
                new HudSettings { Blue = -1 }, new HudSettings { Blue = 256 },
                new HudSettings { Radar = -1 }, new HudSettings { Radar = 3 },
                new HudSettings { Accent = -1 }, new HudSettings { Accent = 4 } })
            {
                invalid.Enabled = true;
                Reject<ArgumentOutOfRangeException>(() => invalid.LaunchArguments(), "invalid arguments");
                Reject<ArgumentOutOfRangeException>(() => invalid.Save(root), "saved invalid value");
            }
            File.WriteAllText(marker, channel + "X");
            Check(!HudSettings.Load(root).Enabled, "foreign install");
            Reject<InvalidDataException>(() => hud.Save(root), "malformed marker");
            Check(File.ReadAllText(profile) == saved, "rejected save changed settings");
            File.WriteAllText(marker, channel);
            hud.Enabled = false;
            hud.Accent = 1;
            hud.Save(root);
            copy = HudSettings.Load(root);
            Check(!copy.Enabled && copy.Compact && copy.Accent == 1 &&
                copy.ShareCode() == hud.ShareCode(), "atomic replacement");
            Check(File.ReadAllText(cfg) == original && File.ReadAllText(marker) == channel &&
                Directory.GetFiles(root).Length == 2, "changed game or left temporary files");
            File.WriteAllText(profile, saved.Replace("-131-", "-101-"));
            Check(!HudSettings.Load(root).Enabled, "corrupted local settings");
            File.Delete(profile);
            Directory.CreateDirectory(profile);
            Reject<InvalidDataException>(() => hud.Save(root), "directory as settings");
            Check(!HudSettings.Load(root).Enabled, "unexpected file type");
        }

        public static int Main()
        {
            CheckCodes();
            string root = Path.Combine(Path.GetTempPath(), "tb240-hud-" + Guid.NewGuid().ToString("N"));
            Directory.CreateDirectory(root);
            try { CheckFiles(root); }
            finally { Directory.Delete(root, true); }
            Console.WriteLine("[OK] HudSettings: {0} offline checks.", checks);
            return 0;
        }
    }
}
