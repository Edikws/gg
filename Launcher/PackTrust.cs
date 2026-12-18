using System;
using System.Collections.Generic;
using System.Globalization;
using System.IO;
using System.Security.Cryptography;
using System.Text;
using System.Text.RegularExpressions;

namespace TBClientLauncher
{
    internal sealed class PackEntry
    {
        internal string Path;
        internal int Size;
        internal string Sha256;
    }

    internal sealed class PackManifest
    {
        internal int Revision;
        internal string Notes;
        internal readonly List<PackEntry> Files = new List<PackEntry>();
    }

    internal sealed class PackTrust
    {
        private const string GameUI = "cstrike/cl_dlls/GameUI.dll";
        private static readonly HashSet<string> Binaries = new HashSet<string>(StringComparer.Ordinal) {
            "cstrike.exe", "FileSystem_Proxy.dll", "next_engine_mini.dll", "nitro_api2.dll",
            "vgui2.dll", "cstrike/cl_dlls/client_mini.dll", GameUI
        };
        private static readonly UTF8Encoding Utf8 = new UTF8Encoding(false, true);
        private static readonly Regex Device = new Regex(
            @"\A(?:CON|PRN|AUX|NUL|COM[1-9¹²³]|LPT[1-9¹²³]) *(?:\.|\z)",
            RegexOptions.IgnoreCase | RegexOptions.CultureInvariant);
        private readonly string root;
        private readonly RSAParameters key;

        internal PackTrust(string root)
        {
            this.root = root.TrimEnd('\\');
            if (!Exists(this.root, true)) throw new DirectoryNotFoundException("Папка игры не найдена.");
            string pin = Path.Combine(this.root, "tb-public.xml");
            if (!Exists(pin, false))
                throw new InvalidDataException("Нет tb-public.xml. Открой ярлык TBClient или запусти лаунчер из папки игры.");

            // Read only the exact public-key XML emitted by the publisher.
            string xml;
            using (var stream = File.OpenRead(pin))
            {
                if (stream.Length > 1024) throw new InvalidDataException("Неверный размер tb-public.xml.");
                using (var reader = new BinaryReader(stream))
                    xml = Utf8.GetString(reader.ReadBytes((int)stream.Length));
            }
            Match m = Regex.Match(xml, @"\A<RSAKeyValue><Modulus>([A-Za-z0-9+/]{512})</Modulus><Exponent>AQAB</Exponent></RSAKeyValue>\z");
            if (!m.Success) throw new InvalidDataException("Требуется открытый ключ TBClient RSA-3072.");
            byte[] modulus = Convert.FromBase64String(m.Groups[1].Value);
            if (modulus[0] < 128 || (modulus[383] & 1) == 0)
                throw new InvalidDataException("Неверный модуль открытого ключа TBClient.");
            key = new RSAParameters { Modulus = modulus, Exponent = new byte[] { 1, 0, 1 } };
            using (var rsa = OpenKey())
            {
                if (!rsa.PublicOnly || rsa.KeySize != 3072)
                    throw new InvalidDataException("Открытый ключ TBClient не прошёл проверку.");
            }
        }

        private RSACryptoServiceProvider OpenKey()
        {
            var parameters = new CspParameters(24) { Flags = CspProviderFlags.CreateEphemeralKey };
            var rsa = new RSACryptoServiceProvider(parameters);
            try
            {
                rsa.PersistKeyInCsp = false;
                rsa.ImportParameters(key);
                return rsa;
            }
            catch { rsa.Dispose(); throw; }
        }

        internal bool Exists(string absolutePath, bool folder)
        {
            if (string.IsNullOrEmpty(absolutePath) || absolutePath.Length > 248 ||
                !Regex.IsMatch(absolutePath, @"\A[A-Za-z]:\\.+\z") ||
                !(absolutePath.Equals(root, StringComparison.OrdinalIgnoreCase) ||
                  absolutePath.StartsWith(root + "\\", StringComparison.OrdinalIgnoreCase)))
                throw new InvalidDataException("Путь за пределами папки игры или слишком длинный.");

            string[] names = absolutePath.Substring(3).Split('\\');
            foreach (string name in names)
            {
                if (name.Length == 0 || name.EndsWith(".", StringComparison.Ordinal) ||
                    name.EndsWith(" ", StringComparison.Ordinal) || Device.IsMatch(name) ||
                    name.IndexOfAny(Path.GetInvalidFileNameChars()) >= 0)
                    throw new InvalidDataException("Недопустимое имя в пути TBClient.");
            }

            // Inspect each component before accessing the next. File.Exists would
            // also return false on access errors, which must stop the update.
            string current = absolutePath.Substring(0, 3);
            for (int i = -1; i < names.Length; ++i)
            {
                if (i >= 0) current = Path.Combine(current, names[i]);
                if (!String.Equals(current, Path.GetFullPath(current), StringComparison.Ordinal))
                    throw new InvalidDataException("Неоднозначный путь TBClient.");
                FileAttributes attributes;
                try { attributes = File.GetAttributes(current); }
                catch (FileNotFoundException) { return false; }
                catch (DirectoryNotFoundException) { return false; }
                bool directory = (attributes & FileAttributes.Directory) != 0;
                if ((attributes & FileAttributes.ReparsePoint) != 0 || directory != (folder || i < names.Length - 1))
                    throw new InvalidDataException("Ссылка или неверный тип файла в папке TBClient.");
            }
            return true;
        }

        internal string Target(string name)
        {
            if (String.IsNullOrEmpty(name) || name.Length > 150 || name.Contains(".."))
                throw InvalidPack();
            if (!Binaries.Contains(name))
            {
                if (!Regex.IsMatch(name, @"\Acstrike/(?:resource|gfx)/tbclient/.+\.(?:tga|bmp|png|jpg|jpeg|res|txt|wav)\z"))
                    throw InvalidPack();
                foreach (string component in name.Split('/'))
                {
                    if (!Regex.IsMatch(component, @"\A[A-Za-z0-9_-][A-Za-z0-9_.-]{0,62}\z") ||
                        component.EndsWith(".", StringComparison.Ordinal) || Device.IsMatch(component))
                        throw InvalidPack();
                }
            }
            string path = Path.Combine(root, name.Replace('/', '\\'));
            Exists(path, false);
            return path;
        }

        // Callers validate the path with Exists or Target immediately before use.
        internal static string Digest(string absolutePath)
        {
            try
            {
                using (var stream = File.OpenRead(absolutePath))
                using (var sha = SHA256.Create())
                    return BitConverter.ToString(sha.ComputeHash(stream)).Replace("-", "").ToLowerInvariant();
            }
            catch (FileNotFoundException) { return "-"; }
            catch (DirectoryNotFoundException) { return "-"; }
        }

        private static InvalidDataException InvalidPack()
        {
            return new InvalidDataException("Некорректный манифест обновления TBClient.");
        }

        private static byte[] Base64(string text)
        {
            byte[] data;
            try { data = Convert.FromBase64String(text); }
            catch (FormatException) { throw InvalidPack(); }
            if (data.Length == 0 || Convert.ToBase64String(data) != text) throw InvalidPack();
            return data;
        }

        internal PackManifest Read(byte[] envelope)
        {
            if (envelope == null || envelope.Length == 0 || envelope.Length > 131072)
                throw InvalidPack();
            byte[] payload = null, signature = null;
            var outer = new PackJson(envelope);
            outer.Fields(delegate(string field) {
                switch (field)
                {
                    case "payload": payload = Base64(outer.Text()); break;
                    case "signature": signature = Base64(outer.Text()); break;
                    default: throw InvalidPack();
                }
            });
            outer.Finish();
            if (payload == null || signature == null || signature.Length != 384) throw InvalidPack();
            using (var rsa = OpenKey())
            {
                if (!rsa.VerifyData(payload, "SHA256", signature))
                    throw new InvalidDataException("Подпись обновления TBClient не прошла проверку.");
            }

            var doc = new PackJson(payload);
            var pack = new PackManifest();
            string channel = null;
            doc.Fields(delegate(string field) {
                switch (field)
                {
                    case "channel": channel = doc.Text(); break;
                    case "revision": pack.Revision = doc.PositiveInt(); break;
                    case "notes": pack.Notes = doc.Text(); break;
                    case "files": ReadFiles(doc, pack.Files); break;
                    default: throw InvalidPack();
                }
            });
            doc.Finish();
            if (channel != "TBClient-Windows-v1" || pack.Revision == 0 || pack.Files.Count == 0 ||
                pack.Notes == null || Encoding.UTF32.GetByteCount(pack.Notes) > 960 || Regex.IsMatch(pack.Notes, @"\p{Cc}"))
                throw InvalidPack();
            return pack;
        }

        private void ReadFiles(PackJson doc, List<PackEntry> files)
        {
            var names = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
            var dirs = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
            var sizes = new Dictionary<string, int>(StringComparer.Ordinal);
            long total = 0;
            doc.Expect('[');
            do
            {
                if (files.Count >= 256) throw InvalidPack();
                var item = new PackEntry();
                doc.Fields(delegate(string field) {
                    switch (field)
                    {
                        case "path": item.Path = doc.Text(); break;
                        case "size": item.Size = doc.PositiveInt(); break;
                        case "sha256": item.Sha256 = doc.Text(); break;
                        default: throw InvalidPack();
                    }
                });
                if (item.Size == 0 || item.Size > 33554432 || item.Sha256 == null ||
                    !Regex.IsMatch(item.Sha256, @"\A[a-f0-9]{64}\z")) throw InvalidPack();
                total += item.Size;
                int previous;
                if (total > 134217728 || (sizes.TryGetValue(item.Sha256, out previous) && previous != item.Size))
                    throw InvalidPack();
                sizes[item.Sha256] = item.Size;
                Target(item.Path);
                if (!names.Add(item.Path) || dirs.Contains(item.Path)) throw InvalidPack();
                string parent = item.Path;
                int slash;
                while ((slash = parent.LastIndexOf('/')) >= 0)
                {
                    parent = parent.Substring(0, slash);
                    if (names.Contains(parent)) throw InvalidPack();
                    dirs.Add(parent);
                }
                files.Add(item);
            } while (doc.Take(','));
            doc.Expect(']');
            if (!names.Contains(GameUI)) throw InvalidPack();
        }

        // Only the fixed manifest grammar is accepted. No type resolution,
        // duplicate-key replacement, recursion, dates or number coercion.
        private sealed class PackJson
        {
            private readonly string input;
            private int cursor;

            internal PackJson(byte[] bytes) { input = Utf8.GetString(bytes); }

            private void Space()
            {
                while (cursor < input.Length && " \t\r\n".IndexOf(input[cursor]) >= 0) ++cursor;
            }

            internal void Finish()
            {
                Space();
                if (cursor != input.Length) throw InvalidPack();
            }

            internal bool Take(char c)
            {
                Space();
                if (cursor == input.Length || input[cursor] != c) return false;
                ++cursor;
                return true;
            }

            internal void Expect(char c) { if (!Take(c)) throw InvalidPack(); }

            internal void Fields(Action<string> read)
            {
                Expect('{');
                var keys = new HashSet<string>(StringComparer.Ordinal);
                do
                {
                    string key = Text();
                    if (!keys.Add(key)) throw InvalidPack();
                    Expect(':');
                    read(key);
                } while (Take(','));
                Expect('}');
            }

            internal int PositiveInt()
            {
                Space();
                int start = cursor;
                if (start == input.Length || input[start] == '0') throw InvalidPack();
                while (cursor < input.Length && input[cursor] >= '0' && input[cursor] <= '9') ++cursor;
                int value;
                if (cursor - start > 10 || !int.TryParse(input.Substring(start, cursor - start),
                    NumberStyles.None, CultureInfo.InvariantCulture, out value)) throw InvalidPack();
                return value;
            }

            internal string Text()
            {
                Expect('"');
                var result = new StringBuilder();
                while (cursor < input.Length)
                {
                    char c = input[cursor++];
                    if (c == '"')
                    {
                        string text = result.ToString();
                        Utf8.GetByteCount(text); // Reject isolated escaped UTF-16 surrogates.
                        return text;
                    }
                    if (c < ' ') throw InvalidPack();
                    if (c == '\\')
                    {
                        if (cursor == input.Length) throw InvalidPack();
                        c = input[cursor++];
                        if (c == 'u')
                        {
                            if (cursor + 4 > input.Length) throw InvalidPack();
                            int code = 0;
                            for (int i = 0; i < 4; ++i)
                            {
                                int digit = "0123456789abcdefABCDEF".IndexOf(input[cursor++]);
                                if (digit < 0) throw InvalidPack();
                                code = (code << 4) | (digit < 16 ? digit : digit - 6);
                            }
                            c = (char)code;
                        }
                        else
                        {
                            int index = "\"\\/bfnrt".IndexOf(c);
                            if (index < 0) throw InvalidPack();
                            c = "\"\\/\b\f\n\r\t"[index];
                        }
                    }
                    result.Append(c);
                }
                throw InvalidPack();
            }
        }
    }
}
