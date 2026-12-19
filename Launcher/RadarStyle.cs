using System;
using System.IO;
using System.Security.Cryptography;
using System.Text;
using System.Text.RegularExpressions;

namespace TBClientLauncher
{
    // The classic HUD atlas names are the only references switched by this feature.
    internal static class RadarStyle
    {
        private static readonly object Sync = new object();
        private static readonly Encoding Latin = Encoding.GetEncoding(28591);
        private static readonly string[] Original = { "radar320", "radar640", "radaropaque640" };
        private static readonly string[] Rings = { "tbr1s", "tbr1l", "tbr1o" };
        private static readonly string[] Grid = { "tbr2s", "tbr2l", "tbr2o" };
#if TB_MODERN_240
        private const string GameUI = ModernBuild.MenuHash;
#else
        private const string GameUI = "A958CD838426C13EC1EBFFCBE66F644BDA319C1DECB13B9814E9C3AB1CD300CA";
#endif
        private const string Unknown = "Формат классического радара не распознан. Проверь cstrike\\sprites\\hud.txt и исходные SPR.";

        // Draw at pixel centers. Transparent texels are black in additive mode,
        // and index 255 in alpha-test mode. HUD blips remain engine-owned.
        private static byte Pixel(int x, int y, int size, bool grid, bool opaque)
        {
            int half = size / 2, edge = half - 2;
            double a = Math.Abs(x + .5 - half), b = Math.Abs(y + .5 - half);
            double hi = Math.Max(a, b), lo = Math.Min(a, b);
            double d = grid ? hi : Math.Sqrt(a * a + b * b);
            if (d > edge) return opaque ? (byte)255 : (byte)0;
            double inset = edge - d;
            if (inset < 1.0) return 4;
            if (inset < 3.0 && (grid ? lo > edge * .72 : lo < edge * .13)) return 6;
            if (inset < 5.0 && lo < 1.0) return 5;
            if (d < 3) return 1;
            if (grid)
            {
                int step = size / 8;
                if (lo < 1 && ((int)hi % 6) < 3) return 4;
                if ((x % step == 0 || y % step == 0) && inset > 4) return 2;
            }
            else
            {
                if (Math.Abs(d - edge * .35) < .55 || Math.Abs(d - edge * .68) < .55) return 3;
                if (lo < 1 && ((int)hi % 6) < 2) return 2;
                if (inset < 4 && hi - lo < 1) return 5;
            }
            return 1;
        }

        // GoldSrc IDSP v2, one centered VP-parallel frame, 256 RGB entries.
        internal static byte[] Sprite(int style, int slot)
        {
            if ((style != 1 && style != 2) || slot < 0 || slot > 2)
                throw new ArgumentOutOfRangeException();
            int size = slot == 0 ? 64 : 128;
            bool opaque = slot == 2;
            int[] palette = !opaque
                ? new[] { 0, 0x080808, 0x232323, 0x363636, 0x666666, 0x999999, 0xC8C8C8 }
                : new[] { 0, 0x101B24, 0x1C3440, 0x285162, 0x51879B, 0x8DDFF1, 0xFF993C };
            using (var output = new MemoryStream())
            using (var writer = new BinaryWriter(output))
            {
                writer.Write(0x50534449); writer.Write(2); writer.Write(2); writer.Write(opaque ? 3 : 1);
                writer.Write((float)(size / Math.Sqrt(2)));
                writer.Write(size); writer.Write(size); writer.Write(1);
                writer.Write(0f); writer.Write(1); writer.Write((ushort)256);
                for (int i = 0; i < 256; ++i)
                {
                    int rgb = i < palette.Length ? palette[i] : (i == 255 && opaque ? 255 : 0);
                    writer.Write((byte)(rgb >> 16)); writer.Write((byte)((rgb >> 8) & 255));
                    writer.Write((byte)(rgb & 255));
                }
                writer.Write(0); writer.Write(-size / 2); writer.Write(size / 2);
                writer.Write(size); writer.Write(size);
                for (int y = 0; y < size; ++y)
                    for (int x = 0; x < size; ++x)
                        writer.Write(Pixel(x, y, size, style == 2, opaque));
                return output.ToArray();
            }
        }

        // Keep comments, tabs, line endings and unrelated byte values intact.
        internal static string Render(string original, int style)
        {
            if (style < 0 || style > 2) throw new ArgumentOutOfRangeException("style");
            if (String.IsNullOrEmpty(original) || original.IndexOf('\0') >= 0 ||
                !Regex.IsMatch(original, @"\A[ \t]*[1-9][0-9]{0,3}[ \t]*\r?\n"))
                throw new InvalidDataException(Unknown);
            string[] names = style == 1 ? Rings : style == 2 ? Grid : Original;
            string[] lines = original.Split('\n');
            int seen = 0;
            for (int i = 1; i < lines.Length; ++i)
            {
                int comment = lines[i].IndexOf("//", StringComparison.Ordinal);
                string row = comment < 0 ? lines[i] : lines[i].Substring(0, comment);
                MatchCollection fields = Regex.Matches(row, @"\S+");
                if (fields.Count == 0) continue;
                if (fields.Count >= 3 && Regex.IsMatch(fields[2].Value, @"\Atbr[12][slo]\z", RegexOptions.IgnoreCase))
                    throw new InvalidDataException(Unknown);
                string key = fields[0].Value.ToLowerInvariant();
                if (key != "radar" && key != "radaropaque") continue;
                if (fields.Count != 7) throw new InvalidDataException(Unknown);
                int slot = key == "radaropaque" ? 2 : fields[1].Value == "320" ? 0 : 1;
                string side = slot == 0 ? "64" : "128";
                Match file = fields[2];
                if ((seen & (1 << slot)) != 0 || fields[1].Value != (slot == 0 ? "320" : "640") ||
                    file.Value != Original[slot] || fields[3].Value != "0" || fields[4].Value != "0" ||
                    fields[5].Value != side || fields[6].Value != side)
                    throw new InvalidDataException(Unknown);
                seen |= 1 << slot;
                lines[i] = lines[i].Remove(file.Index, file.Length).Insert(file.Index, names[slot]);
            }
            if (seen != 7) throw new InvalidDataException(Unknown);
            return String.Join("\n", lines);
        }

        private static void PlainDirectory(string path)
        {
            for (DirectoryInfo dir = new DirectoryInfo(path); dir != null; dir = dir.Parent)
                if (!dir.Exists || (dir.Attributes & FileAttributes.ReparsePoint) != 0)
                    throw new IOException("Папка радара недоступна или является ссылкой.");
        }

        private static bool Exists(string path)
        {
            PlainDirectory(Path.GetDirectoryName(path));
            FileAttributes attr;
            try { attr = File.GetAttributes(path); }
            catch (FileNotFoundException) { return false; }
            if ((attr & (FileAttributes.ReparsePoint | FileAttributes.Directory)) != 0)
                throw new IOException("Обнаружена ссылка или папка вместо файла радара.");
            return true;
        }

        private static string Read(string path)
        {
            if (!Exists(path)) return null;
            using (var input = File.OpenRead(path))
            using (var reader = new BinaryReader(input))
            {
                if (input.Length > 65536) throw new InvalidDataException(Unknown);
                return Latin.GetString(reader.ReadBytes((int)input.Length));
            }
        }

        internal static bool Compatible(byte[] bytes, int slot)
        {
            int side = slot == 0 ? 64 : 128;
            return bytes.Length == 830 + side * side &&
                BitConverter.ToInt32(bytes, 0) == 0x50534449 &&
                BitConverter.ToInt32(bytes, 4) == 2 && BitConverter.ToInt32(bytes, 8) == 2 &&
                BitConverter.ToInt32(bytes, 12) == (slot == 2 ? 3 : 1) &&
                BitConverter.ToInt32(bytes, 20) == side && BitConverter.ToInt32(bytes, 24) == side &&
                BitConverter.ToInt32(bytes, 28) == 1 && BitConverter.ToUInt16(bytes, 40) == 256 &&
                BitConverter.ToInt32(bytes, 810) == 0 &&
                BitConverter.ToInt32(bytes, 814) == -side / 2 && BitConverter.ToInt32(bytes, 818) == side / 2 &&
                BitConverter.ToInt32(bytes, 822) == side && BitConverter.ToInt32(bytes, 826) == side;
        }

        private static string Folder(string game)
        {
            string local = Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData);
#if TB_MODERN_240
            string root = Path.Combine(local, ModernBuild.Folder);
#else
            string root = Path.Combine(local, "TBClient-Test-240");
#endif
            if (String.IsNullOrWhiteSpace(game) || !Regex.IsMatch(local, @"\A[A-Za-z]:\\") ||
                !String.Equals(game.TrimEnd('\\'), root, StringComparison.OrdinalIgnoreCase) ||
                (Read(Path.Combine(root, "tb-base-240.txt")) ?? "").TrimEnd('\r', '\n') != "TBClient-Menu-240-v1")
                throw new IOException("Настройка радара доступна только для тестовой копии TBClient 2.4.0.");
            string module = Path.Combine(root, @"cstrike\cl_dlls\GameUI.dll");
            if (!Exists(module)) throw new IOException("Не найдена оригинальная GameUI.dll.");
            using (var sha = SHA256.Create())
            using (var input = File.OpenRead(module))
                if (BitConverter.ToString(sha.ComputeHash(input)).Replace("-", "") != GameUI)
                    throw new InvalidDataException("Проверь оригинальную GameUI.dll версии 2.4.0.");
            string folder = Path.Combine(root, @"cstrike\sprites");
            for (int i = 0; i < Original.Length; ++i)
            {
                string sprite = Read(Path.Combine(folder, Original[i] + ".spr"));
                if (sprite == null || !Compatible(Latin.GetBytes(sprite), i)) throw new InvalidDataException(Unknown);
            }
            return folder;
        }

        // New files use no-overwrite moves. Only hud.txt is ever replaced.
        private static void Save(string path, string expected, string value)
        {
            string temp = path + "." + Guid.NewGuid().ToString("N");
            string previous = temp + ".old";
            PlainDirectory(Path.GetDirectoryName(path));
            bool created = false;
            try
            {
                using (var stream = new FileStream(temp, FileMode.CreateNew, FileAccess.Write, FileShare.None))
                {
                    created = true;
                    byte[] data = Latin.GetBytes(value);
                    stream.Write(data, 0, data.Length);
                    stream.Flush(true);
                }
                if (Read(temp) != value || Read(path) != expected)
                    throw new IOException("Файл радара изменился во время записи.");
                if (expected == null) File.Move(temp, path);
                else
                {
                    File.Replace(temp, path, previous);
                    if (Read(previous) != expected)
                    {
                        if (Read(path) == value) File.Replace(previous, path, null);
                        throw new IOException("Файл hud.txt изменился во время записи.");
                    }
                    File.Delete(previous);
                }
                created = false;
            }
            finally { if (created) File.Delete(temp); }
        }

        private static void Assets(string folder, int style, bool create)
        {
            string[] names = style == 1 ? Rings : Grid;
            string[] missing = new string[3];
            for (int i = 0; i < names.Length; ++i)
            {
                string path = Path.Combine(folder, names[i] + ".spr");
                string value = Latin.GetString(Sprite(style, i));
                string existing = Read(path);
                if (existing == null && create) missing[i] = value;
                else if (existing != value)
                    throw new IOException("Файл " + names[i] + ".spr отсутствует или изменён. Проверь папку sprites.");
            }
            for (int i = 0; i < names.Length; ++i)
                if (missing[i] != null) Save(Path.Combine(folder, names[i] + ".spr"), null, missing[i]);
        }

        internal static int Identify(string original, string hud)
        {
            if (Render(original, 0) == hud) return 0;
            if (Render(original, 1) == hud) return 1;
            if (Render(original, 2) == hud) return 2;
            throw new IOException("В hud.txt есть другие изменения. Они сохранены.");
        }

        public static int Current(string game)
        {
            lock (Sync)
            {
                try
                {
                    string dir = Folder(game);
                    string path = Path.Combine(dir, "hud.txt");
                    string current = Read(path);
                    int style = Identify(Read(path + ".tb240.bak") ?? current, current);
                    if (style > 0) Assets(dir, style, false);
                    return style;
                }
                catch (IOException) { return -1; }
                catch (InvalidDataException) { return -1; }
                catch (UnauthorizedAccessException) { return -1; }
                catch (ArgumentException) { return -1; }
            }
        }

        public static void Apply(string game, int style)
        {
            if (style < 0 || style > 2) throw new ArgumentOutOfRangeException("style");
            lock (Sync)
            {
                string dir = Folder(game);
                string path = Path.Combine(dir, "hud.txt");
                string backup = Read(path + ".tb240.bak");
                if (style == 0 && backup == null) return;
                string current = Read(path);
                string original = backup ?? current;
                int before = Identify(original, current);
                string next = Render(original, style);
                if (style > 0) Assets(dir, style, true);
                if (before == style) return;
                if (backup == null) Save(path + ".tb240.bak", null, original);
                if (Read(path + ".tb240.bak") != original) throw new IOException("Изменилась копия hud.txt.");
                Save(path, current, next);
            }
        }
    }
}
