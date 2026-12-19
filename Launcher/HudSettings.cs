using System;
using System.Globalization;
using System.IO;
using System.Security.Cryptography;
using System.Text;
using System.Text.RegularExpressions;

namespace TBClientLauncher
{
    internal sealed class HudSettings
    {
        public bool Enabled;
        public int Shape, Size;
        public int Red = 50, Green = 250, Blue = 50;
        public bool Translucent = true, Dynamic = true;
        public int Radar, Accent;
        public bool Compact;

        private const string FileName = "tb240-hud.txt";
        private const string Channel = "TBClient-Menu-240-v1";
        private static readonly string[] Sizes = { "auto", "extra_small", "small", "medium", "large" };
        private static readonly CultureInfo Invariant = CultureInfo.InvariantCulture;

        private static int Bit(bool value) { return value ? 1 : 0; }

        private void Validate()
        {
            if (Shape < 0 || Shape > 3 || Size < 0 || Size >= Sizes.Length ||
                Red < 0 || Red > 255 || Green < 0 || Green > 255 || Blue < 0 || Blue > 255 ||
                Radar < 0 || Radar > 2 || Accent < 0 || Accent > 3)
                throw new ArgumentOutOfRangeException("settings", "Недопустимое значение настройки TBClient.");
        }

        public string LaunchArguments()
        {
            if (!Enabled) return String.Empty;
            Validate();
            // All command names, sizes and separators are constants. No source text is passed through.
            return String.Format(Invariant,
                " +cl_crosshair_type {0} +cl_crosshair_color \"{1} {2} {3}\" +cl_crosshair_size {4}" +
                " +cl_crosshair_translucent {5} +cl_dynamiccrosshair {6} +cl_radartype {7} {8}",
                Shape, Red, Green, Blue, Sizes[Size], Bit(Translucent), Bit(Dynamic),
                Radar == 1 ? 1 : 0, Radar == 2 ? "+hideradar" : "+drawradar");
        }

        // The shared form carries only HUD settings. The private form also saves local UI choices.
        private string Encode(bool local)
        {
            Validate();
            string payload = String.Format(Invariant, "TB24-{0}{1}{2}{3}{4}-{5:X2}{6:X2}{7:X2}",
                Shape, Size, Bit(Translucent), Bit(Dynamic), Radar, Red, Green, Blue);
            if (local) payload += String.Format(Invariant, "-{0}{1}{2}", Bit(Enabled), Accent, Bit(Compact));

            // Short typo check, not an authentication token.
            using (var sha = SHA256.Create())
            {
                byte[] hash = sha.ComputeHash(Encoding.ASCII.GetBytes(payload));
                return payload + "-" + BitConverter.ToString(hash, 0, 3).Replace("-", "");
            }
        }

        private static HudSettings Decode(string code, bool local)
        {
            const string error = "Неверный код настроек TBClient или контрольная сумма.";
            if (code == null || code.Length != (local ? 28 : 24)) throw new FormatException(error);
            code = code.ToUpperInvariant();
            string pattern = @"\ATB24-[0-3][0-4][01][01][0-2]-[0-9A-F]{6}" +
                (local ? "-[01][0-3][01]" : "") + @"-[0-9A-F]{6}\z";
            if (!Regex.IsMatch(code, pattern)) throw new FormatException(error);

            var hud = new HudSettings {
                Shape = code[5] - '0', Size = code[6] - '0', Translucent = code[7] == '1',
                Dynamic = code[8] == '1', Radar = code[9] - '0',
                Red = Int32.Parse(code.Substring(11, 2), NumberStyles.HexNumber, Invariant),
                Green = Int32.Parse(code.Substring(13, 2), NumberStyles.HexNumber, Invariant),
                Blue = Int32.Parse(code.Substring(15, 2), NumberStyles.HexNumber, Invariant),
                Enabled = !local || code[18] == '1'
            };
            if (local)
            {
                hud.Accent = code[19] - '0';
                hud.Compact = code[20] == '1';
            }
            if (hud.Encode(local) != code) throw new FormatException(error);
            return hud;
        }

        public string ShareCode() { return Encode(false); }
        public static HudSettings ParseCode(string code) { return Decode(code, false); }

        private static bool Exists(string path, bool directory)
        {
            FileAttributes flags;
            try { flags = File.GetAttributes(path); }
            catch (FileNotFoundException) { return false; }
            catch (DirectoryNotFoundException) { return false; }
            if ((flags & FileAttributes.ReparsePoint) != 0 ||
                ((flags & FileAttributes.Directory) != 0) != directory)
                throw new InvalidDataException("Ссылка или неверный тип файла TBClient.");
            return true;
        }

        private static string ReadSmall(string path, int limit)
        {
            if (!Exists(path, false)) return null;
            using (var stream = File.OpenRead(path))
            using (var reader = new BinaryReader(stream))
            {
                if (stream.Length > limit) throw new InvalidDataException("Слишком большой файл настроек.");
                return Encoding.UTF8.GetString(reader.ReadBytes((int)stream.Length)).TrimStart('\uFEFF');
            }
        }

        private static string CheckGame(string game)
        {
            if (String.IsNullOrEmpty(game)) throw new InvalidDataException("Нет пути к игре.");
            char separator = Path.DirectorySeparatorChar;
            game = game.Replace(Path.AltDirectorySeparatorChar, separator).TrimEnd(separator);
            if ((separator == '\\' && !Regex.IsMatch(game, @"\A[A-Za-z]:\\")) ||
                !Path.IsPathRooted(game) || Path.GetFullPath(game) != game)
                throw new InvalidDataException("Нужен абсолютный путь к тестовой копии.");
            string current = Path.GetPathRoot(game);
            if (!Exists(current, true)) throw new DirectoryNotFoundException();
            foreach (string part in game.Substring(current.Length).Split(separator))
            {
                if (part.Length == 0 || part.IndexOfAny(Path.GetInvalidFileNameChars()) >= 0 ||
                    part.EndsWith(".", StringComparison.Ordinal) || part.EndsWith(" ", StringComparison.Ordinal))
                    throw new InvalidDataException("Недопустимое имя папки TBClient.");
                current = Path.Combine(current, part);
                if (!Exists(current, true)) throw new DirectoryNotFoundException();
            }
            string marker = ReadSmall(Path.Combine(game, "tb-base-240.txt"), 64);
            if (marker == null || marker.TrimEnd('\r', '\n') != Channel)
                throw new InvalidDataException("Проверь маркер тестовой копии tb-base-240.txt.");
            return game;
        }

        public static HudSettings Load(string game)
        {
            try
            {
                game = CheckGame(game);
                string saved = ReadSmall(Path.Combine(game, FileName), 64);
                if (saved != null) return Decode(saved.TrimEnd('\r', '\n'), true);
                string dir = Path.Combine(game, "cstrike");
                if (Exists(dir, true))
                    return ReadConfig(ReadSmall(Path.Combine(dir, "config.cfg"), 256 * 1024));
            }
            catch (InvalidDataException) { }
            catch (IOException) { }
            catch (UnauthorizedAccessException) { }
            catch (FormatException) { }
            // A missing, unreadable or corrupt profile must never enable overrides.
            return new HudSettings();
        }

        private static HudSettings ReadConfig(string config)
        {
            var hud = new HudSettings();
            if (String.IsNullOrEmpty(config)) return hud;
            bool hide = false;
            foreach (string raw in config.Split('\r', '\n'))
            {
                if (raw.Length == 0 || raw.Length > 256) continue;
                string line = raw.Trim(' ', '\t').ToLowerInvariant();
                if (line == "drawradar" || line == "hideradar") { hide = line == "hideradar"; continue; }
                if (!line.StartsWith("cl_", StringComparison.Ordinal)) continue;
                int split = line.IndexOfAny(new[] { ' ', '\t' });
                if (split < 0) continue;
                string value = line.Substring(split).Trim(' ', '\t');
                if (value.Length >= 2 && value[0] == '"' && value[value.Length - 1] == '"')
                    value = value.Substring(1, value.Length - 2);
                switch (line.Substring(0, split))
                {
                    case "cl_crosshair_type":
                        if (value.Length == 1 && value[0] >= '0' && value[0] <= '3') hud.Shape = value[0] - '0';
                        break;
                    case "cl_crosshair_size":
                        int index = Array.IndexOf(Sizes, value);
                        if (index >= 0) hud.Size = index;
                        break;
                    case "cl_crosshair_color":
                        string[] rgb = value.Split(new[] { ' ', '\t' }, StringSplitOptions.RemoveEmptyEntries);
                        byte r, g, b;
                        if (rgb.Length == 3 && Byte.TryParse(rgb[0], NumberStyles.None, Invariant, out r) &&
                            Byte.TryParse(rgb[1], NumberStyles.None, Invariant, out g) &&
                            Byte.TryParse(rgb[2], NumberStyles.None, Invariant, out b))
                        {
                            hud.Red = r; hud.Green = g; hud.Blue = b;
                        }
                        break;
                    case "cl_crosshair_translucent":
                        if (value == "0" || value == "1") hud.Translucent = value == "1";
                        break;
                    case "cl_dynamiccrosshair":
                        if (value == "0" || value == "1") hud.Dynamic = value == "1";
                        break;
                    case "cl_radartype":
                        if (value == "0" || value == "1") hud.Radar = value == "1" ? 1 : 0;
                        break;
                }
            }
            if (hide) hud.Radar = 2;
            return hud;
        }

        public void Save(string game)
        {
            byte[] data = Encoding.ASCII.GetBytes(Encode(true));
            game = CheckGame(game);
            string target = Path.Combine(game, FileName);
            bool replace = Exists(target, false);
            string temp = target + "." + Guid.NewGuid().ToString("N") + ".tmp";
            bool created = false;
            try
            {
                using (var stream = new FileStream(temp, FileMode.CreateNew, FileAccess.Write, FileShare.None))
                {
                    created = true;
                    stream.Write(data, 0, data.Length);
                    stream.Flush(true);
                }
                CheckGame(game);
                if (!Exists(temp, false) || Exists(target, false) != replace)
                    throw new IOException("Файл настроек изменён во время записи.");
                if (replace) File.Replace(temp, target, null);
                else File.Move(temp, target);
                created = false;
            }
            finally
            {
                if (created && Exists(temp, false)) File.Delete(temp);
            }
        }
    }
}
