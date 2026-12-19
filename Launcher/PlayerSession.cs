using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Drawing;
using System.Globalization;
using System.IO;
using System.Linq;
using System.Net;
using System.Runtime.Serialization;
using System.Runtime.Serialization.Json;
using System.Security.Cryptography;
using System.Text;
using System.Text.RegularExpressions;
using System.Windows.Forms;
using Microsoft.Win32;

namespace TBClientLauncher
{
    // Share only the protected TB ID across releases. Consent and pending events are per channel.
    internal sealed class PlayerSession
    {
        private static readonly Encoding Utf8 = new UTF8Encoding(false);
        private const string Endpoint = "https://gc.top-boost.net/tb/events";
        private const string TraceVariable = "TBCLIENT_SESSION_FILE";
        private readonly string game, identityFile, queue, enabled, consent, presence, nickname;
        private string token, profile, session, log;
        private bool prepared, sharing, live;

        public PlayerSession(string game)
        {
            this.game = Path.GetFullPath(game);
            string profileRoot = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "TBClientProfile");
            identityFile = Path.Combine(profileRoot, "profile.key");
            string home = Path.Combine(profileRoot, "240");
            queue = Path.Combine(home, "pending");
            enabled = Path.Combine(this.game, "tb-collector.enabled");
            consent = Path.Combine(home, "sharing.txt");
            presence = Path.Combine(home, "presence.txt");
            nickname = Path.Combine(home, "nickname.txt");
        }

        private static string Hex(byte[] hash)
        {
            return BitConverter.ToString(hash).Replace("-", "");
        }

        private static string ReadSetting(string path)
        {
            return File.Exists(path) ? File.ReadAllText(path, Utf8).TrimEnd('\r','\n') : "";
        }

        private static void WriteBytes(string path, byte[] data)
        {
            string tmp = path + "." + Guid.NewGuid().ToString("N") + ".tmp";
            try
            {
                File.WriteAllBytes(tmp, data);
                if (File.Exists(path)) File.Replace(tmp, path, null);
                else File.Move(tmp, path);
            }
            finally { if (File.Exists(tmp)) File.Delete(tmp); }
        }

        private void Identity()
        {
            Directory.CreateDirectory(queue);
            if (!File.Exists(identityFile))
            {
                byte[] random = new byte[32];
                using (var generator = RandomNumberGenerator.Create()) generator.GetBytes(random);
                try { WriteBytes(identityFile, ProtectedData.Protect(random, null, DataProtectionScope.CurrentUser)); }
                finally { Array.Clear(random, 0, random.Length); }
            }
            byte[] clear = ProtectedData.Unprotect(File.ReadAllBytes(identityFile), null, DataProtectionScope.CurrentUser);
            try
            {
                using (var sha = SHA256.Create())
                {
                    token = Hex(sha.ComputeHash(clear)).ToLowerInvariant();
                    profile = Hex(sha.ComputeHash(Utf8.GetBytes(token))).Substring(0, 32).ToLowerInvariant();
                }
            }
            finally { Array.Clear(clear, 0, clear.Length); }
        }

        public void Prepare(IWin32Window owner)
        {
            Identity();
            if (File.Exists(enabled) && !File.Exists(consent)) Dialog(owner, true);
            sharing = Allowed();
            live = sharing && ReadSetting(presence) == "Yes";
            prepared = true;
        }

        public void EditProfile(IWin32Window owner)
        {
            Identity();
            Dialog(owner, false);
        }

        private bool Allowed()
        {
            return File.Exists(enabled) && ReadSetting(consent) == "Yes";
        }

        private static bool ValidNick(string value)
        {
            return Regex.IsMatch(value, @"\A[A-Za-z0-9 _~|.\[\]-]{1,31}\z");
        }

        private void Dialog(IWin32Window owner, bool beforePlay)
        {
            bool active = File.Exists(enabled);
            using (var form = new Form())
            {
                form.Text = beforePlay ? "TBClient 2.4.0  /  Первый запуск" : "TBClient 2.4.0  /  Профиль";
                form.FormBorderStyle = FormBorderStyle.FixedDialog;
                form.MinimizeBox = form.MaximizeBox = false;
                form.StartPosition = owner == null ? FormStartPosition.CenterScreen : FormStartPosition.CenterParent;
                form.BackColor = Color.FromArgb(18, 23, 33);
                form.ForeColor = Color.WhiteSmoke;
                form.Font = new Font("Segoe UI", 10);
                form.AutoScaleMode = AutoScaleMode.Font;
                form.ClientSize = new Size(540, 418);
                form.AutoScroll = true;
                var layout = new TableLayoutPanel {
                    Dock = DockStyle.Top, Padding = new Padding(17), ColumnCount = 1,
                    AutoSize = true, AutoSizeMode = AutoSizeMode.GrowAndShrink, GrowStyle = TableLayoutPanelGrowStyle.AddRows
                };
                layout.ColumnStyles.Add(new ColumnStyle(SizeType.Percent, 100));
                layout.Controls.Add(new Label { Text = "TB ID   " + profile, ForeColor = Color.FromArgb(255, 148, 58), AutoSize = true });
                if (beforePlay) layout.Controls.Add(new Label {
                    Text = "Можно играть без передачи статистики. Настройки можно изменить позже.",
                    AutoSize = true, MaximumSize = new Size(472, 0), Margin = new Padding(3, 6, 3, 6)
                });
                layout.Controls.Add(new Label { Text = "Ник игрока. Оставь поле пустым для ника из игры.", AutoSize = true, Margin = new Padding(3, 5, 3, 0) });
                var nick = new TextBox { Text = ReadSetting(nickname), MaxLength = 31, Dock = DockStyle.Top };
                layout.Controls.Add(nick);
                var share = new CheckBox {
                    AutoSize = true, Visible = active, Enabled = active, Checked = active && ReadSetting(consent) == "Yes",
                    Text = "Передавать статистику TBClient 2.4.0 в TOP-BOOST", Margin = new Padding(3, 10, 3, 3)
                };
                layout.Controls.Add(share);
                layout.Controls.Add(new Label {
                    AutoSize = true, MaximumSize = new Size(472, 0), ForeColor = Color.Silver,
                    Text = active ? "Лаунчер передаёт TB ID, UID NextClient, версию GameUI, время запуска и выхода. Хранение до 30 дней. Отключение очищает очередь TBClient 2.4.0. Штатная статистика подключений NextClient работает отдельно."
                                  : "Сбор статистики в этой установке отключён."
                });
                var online = new CheckBox {
                    AutoSize = true, Visible = share.Checked, Enabled = share.Checked, Checked = share.Checked && ReadSetting(presence) == "Yes",
                    Text = "Показывать статус онлайн в панели TOP-BOOST", Margin = new Padding(3, 10, 3, 3)
                };
                layout.Controls.Add(online);
                var hint = new Label { AutoSize = true, Visible = active, MaximumSize = new Size(472, 0), ForeColor = Color.Silver, Margin = new Padding(3, 5, 3, 6) };
                layout.Controls.Add(hint);
                Action refreshOnline = delegate {
                    online.Enabled = online.Visible = share.Checked;
                    if (!share.Checked) online.Checked = false;
                    hint.Text = share.Checked ? "Если включить статус, игра будет отправлять сигнал каждые 30 секунд."
                                              : "При передаче статистики можно отдельно включить статус онлайн.";
                };
                share.CheckedChanged += delegate { refreshOnline(); };
                refreshOnline();
                var actions = new FlowLayoutPanel { Dock = DockStyle.Top, AutoSize = true, Margin = new Padding(0, 8, 0, 0) };
                var save = new Button { Text = beforePlay ? "Сохранить и играть" : "Сохранить", AutoSize = true, BackColor = Color.FromArgb(255, 143, 40), ForeColor = Color.Black, FlatStyle = FlatStyle.Flat };
                var cancel = new Button { Text = beforePlay ? "Пропустить" : "Отмена", AutoSize = true, FlatStyle = FlatStyle.Flat, DialogResult = DialogResult.Cancel };
                save.Click += delegate {
                    if (nick.Text.Length > 0 && !ValidNick(nick.Text))
                    {
                        MessageBox.Show(form, "Допустимы до 31 символа — латиница, цифры, пробелы и _ ~ | . [ ] -", "Ник игрока");
                        return;
                    }
                    form.DialogResult = DialogResult.OK;
                };
                actions.Controls.Add(save);
                actions.Controls.Add(cancel);
                layout.Controls.Add(actions);
                form.Controls.Add(layout);
                form.AcceptButton = save;
                form.CancelButton = cancel;
                if (form.ShowDialog(owner) != DialogResult.OK) return;
                if (active)
                {
                    if (!share.Checked)
                    {
                        WriteBytes(consent, Utf8.GetBytes("No"));
                        File.Delete(presence);
                        foreach (string path in Directory.GetFiles(queue)) File.Delete(path);
                    }
                    else
                    {
                        WriteBytes(presence, Utf8.GetBytes(online.Checked ? "Yes" : "No"));
                        WriteBytes(consent, Utf8.GetBytes("Yes"));
                    }
                }
                if (String.IsNullOrWhiteSpace(nick.Text) || nick.Text == "-") File.Delete(nickname);
                else WriteBytes(nickname, Utf8.GetBytes(nick.Text));
            }
        }

        private static string Uid()
        {
            foreach (RegistryView view in new[] { RegistryView.Default, RegistryView.Registry32 })
            {
                try
                {
                    using (RegistryKey root = RegistryKey.OpenBaseKey(RegistryHive.CurrentUser, view))
                    using (RegistryKey sub = root.OpenSubKey(@"Software\Valve\Half-Life\nextclient\global"))
                    {
                        Guid uid;
                        if (sub != null && Guid.TryParse(Convert.ToString(sub.GetValue("uid")), out uid) && uid != Guid.Empty)
                            return uid.ToString("D").ToUpperInvariant();
                    }
                }
                catch (System.Security.SecurityException) { }
                catch (UnauthorizedAccessException) { }
                catch (IOException) { }
            }
            return "";
        }

        [DataContract]
        private sealed class Metadata
        {
            [DataMember] public string uid;
            [DataMember] public string build;
            [DataMember] public int start;
        }

        [DataContract]
        private sealed class Batch
        {
            [DataMember] public string session;
            [DataMember] public string uid;
            [DataMember] public string build;
            [DataMember] public int start;
            [DataMember] public List<string> lines;
        }

        [DataContract]
        private sealed class Pulse
        {
            [DataMember] public string session;
            [DataMember] public bool pulse = true;
        }

        [DataContract]
        private sealed class Reply
        {
            [DataMember] public string profile = null;
        }

        private static byte[] Json<T>(T value)
        {
            using (var stream = new MemoryStream())
            {
                new DataContractJsonSerializer(typeof(T)).WriteObject(stream, value);
                return stream.ToArray();
            }
        }

        private static T Parse<T>(byte[] value)
        {
            using (var stream = new MemoryStream(value))
                return (T)new DataContractJsonSerializer(typeof(T)).ReadObject(stream);
        }

        private static string Marker(string kind)
        {
            return DateTimeOffset.UtcNow.ToUnixTimeSeconds().ToString(CultureInfo.InvariantCulture) + "\t" + kind + "\t\t\t\t\n";
        }

#if TB_MODERN_240
        private ModernCards cards;
        internal void CloseCards()
        {
            if (cards != null) cards.Dispose();
            cards = null;
        }
#endif
        public void CheckNativeMenu()
        {
            using (var input = File.OpenRead(Path.Combine(game, @"cstrike\cl_dlls\GameUI.dll")))
            using (var sha = SHA256.Create())
#if TB_MODERN_240
                if (Hex(sha.ComputeHash(input)) != ModernBuild.MenuHash)
                    throw new InvalidDataException("GameUI.dll не совпадает с этой сборкой Modern 2.4.0.");
#else
                if (Hex(sha.ComputeHash(input)) != "A958CD838426C13EC1EBFFCBE66F644BDA319C1DECB13B9814E9C3AB1CD300CA")
                    throw new InvalidDataException("Для этой версии требуется оригинальная GameUI.dll из комплекта 2.4.0.");
#endif
            if (!File.Exists(Path.Combine(game, @"cstrike\resource\GameMenu.res")))
                throw new FileNotFoundException("Отсутствует GameMenu.res. Проверь установку меню 2.4.0.");
        }

        public Process Start(string server)
        {
            if (!prepared) throw new InvalidOperationException("Профиль ещё не подготовлен.");
            prepared = false;
            var info = new ProcessStartInfo(Path.Combine(game, "cstrike.exe"), "-game cstrike") {
                WorkingDirectory = game, UseShellExecute = false
            };
            info.EnvironmentVariables.Remove(TraceVariable);
            string nick = ReadSetting(nickname);
            if (ValidNick(nick)) info.Arguments += " +name \"" + nick + "\"";
            info.Arguments += HudSettings.Load(game).LaunchArguments();
            if (server != null)
            {
                if (!ServerFeed.IsValidAddress(server)) throw new InvalidDataException("Некорректный адрес сервера.");
                info.Arguments += " +connect " + server;
            }
            CheckNativeMenu();
            sharing = sharing && Allowed();
            if (sharing)
            {
                foreach (var file in new DirectoryInfo(queue).GetFiles())
                {
                    try { if (file.LastWriteTimeUtc < DateTime.UtcNow.AddDays(-29)) file.Delete(); }
                    catch (IOException) { }
                    catch (UnauthorizedAccessException) { }
                }
                session = Guid.NewGuid().ToString("N");
                log = Path.Combine(queue, session + ".tsv");
                string build;
                using (var input = File.OpenRead(Path.Combine(game, @"cstrike\cl_dlls\GameUI.dll")))
                using (var sha = SHA256.Create()) build = Hex(sha.ComputeHash(input)).Substring(0, 16);
                WriteBytes(Path.ChangeExtension(log, ".json"), Json(new Metadata { uid = Uid(), build = build, start = 0 }));
                File.WriteAllText(log, Marker("launch"), Utf8);
            }
            try
            {
#if TB_MODERN_240
                cards = new ModernCards();
                cards.Attach(info);
#endif
                return Process.Start(info);
            }
            catch
            {
#if TB_MODERN_240
                CloseCards();
#endif
                if (sharing)
                {
                    File.Delete(log);
                    File.Delete(Path.ChangeExtension(log, ".json"));
                }
                throw;
            }
        }

        private static bool PublicServer(string text)
        {
            int split = text.LastIndexOf(':');
            if (split < 1) return false;
            ushort port;
            if (!UInt16.TryParse(text.Substring(split + 1), NumberStyles.None, CultureInfo.InvariantCulture, out port) || port == 0)
                return false;
            string[] parts = text.Substring(0, split).Split('.');
            if (parts.Length != 4) return false;
            byte[] ip = new byte[4];
            for (int i = 0; i < 4; ++i)
                if (!Byte.TryParse(parts[i], NumberStyles.None, CultureInfo.InvariantCulture, out ip[i]) ||
                    parts[i] != ip[i].ToString(CultureInfo.InvariantCulture)) return false;
            int a = ip[0], b = ip[1], c = ip[2];
            return !(a == 0 || a == 10 || a == 127 || a >= 224 ||
                (a == 100 && b >= 64 && b <= 127) || (a == 169 && b == 254) ||
                (a == 172 && b >= 16 && b <= 31) ||
                (a == 192 && (b == 168 || (b == 0 && (c == 0 || c == 2)) || (b == 88 && c == 99))) ||
                (a == 198 && (b == 18 || b == 19 || (b == 51 && c == 100))) ||
                (a == 203 && b == 0 && c == 113));
        }

        private static bool CanSend(string line)
        {
            string[] fields = line.Split('\t');
            if (fields.Length != 6 || fields[4].Length > 96 || fields[5].Length > 96) return false;
            if (!Regex.IsMatch(fields[0], @"\A[0-9]{10}\z") ||
                !Regex.IsMatch(fields[1], @"\A(launch|browser|attempt|engine|joined|map|cancel|error|disconnected|replaced|leave|exit)\z") ||
                !Regex.IsMatch(fields[3], @"\A(quick|card|internet|favorites|history|menu|unknown)?\z") ||
                fields[4].Any(Char.IsControl) || fields[5].Any(Char.IsControl)) return false;
            long at = Int64.Parse(fields[0], CultureInfo.InvariantCulture);
            long now = DateTimeOffset.UtcNow.ToUnixTimeSeconds();
            if (at < now - 30 * 86400 || at > now + 600) return false;
            if (fields[2].Length > 0) return PublicServer(fields[2]);
            return fields[1] == "launch" || fields[1] == "browser" || fields[1] == "exit";
        }

        private void Post(byte[] body)
        {
            if (!Allowed()) throw new OperationCanceledException();
            ServicePointManager.SecurityProtocol = SecurityProtocolType.Tls12;
            var request = (HttpWebRequest)WebRequest.Create(Endpoint);
            request.Method = "POST";
            request.AllowAutoRedirect = false;
            request.Timeout = request.ReadWriteTimeout = 5000;
            request.ContentType = "application/json; charset=utf-8";
            request.ContentLength = body.Length;
            request.Headers.Add("X-TB-Token", token);
            try
            {
                using (var stream = request.GetRequestStream()) stream.Write(body, 0, body.Length);
                using (var response = (HttpWebResponse)request.GetResponse())
                using (var stream = response.GetResponseStream())
                using (var data = new MemoryStream())
                {
                    if (response.StatusCode != HttpStatusCode.OK) throw new InvalidDataException();
                    byte[] buffer = new byte[1024];
                    int n;
                    while ((n = stream.Read(buffer, 0, buffer.Length)) > 0)
                    {
                        if (data.Length + n > 4096) throw new InvalidDataException();
                        data.Write(buffer, 0, n);
                    }
                    Reply reply = Parse<Reply>(data.ToArray());
                    if (reply == null || reply.profile != profile) throw new InvalidDataException();
                }
            }
            catch (WebException e)
            {
                if (e.Response != null) e.Response.Close();
                throw;
            }
        }

        private void Upload(FileInfo file)
        {
            string sid = Path.GetFileNameWithoutExtension(file.Name);
            if (!Regex.IsMatch(sid, @"\A[0-9a-f]{32}\z") || file.Length > 4096) return;
            string path = Path.ChangeExtension(file.FullName, ".tsv");
            if (!File.Exists(path)) return;
            var meta = Parse<Metadata>(Utf8.GetBytes(File.ReadAllText(file.FullName, Utf8)));
            if (meta == null || meta.start < 0 || meta.start >= 100000 ||
                meta.uid == null || meta.build == null ||
                !Regex.IsMatch(meta.build, @"\A[A-Za-z0-9_.-]{1,32}\z") ||
                !Regex.IsMatch(meta.uid, @"\A([0-9A-Fa-f]{8}(-[0-9A-Fa-f]{4}){3}-[0-9A-Fa-f]{12})?\z")) return;
            int start = meta.start, index = 0;
            var lines = new List<string>();
            using (var input = new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.ReadWrite))
            using (var reader = new StreamReader(input, Utf8))
            {
                var line = new StringBuilder();
                int ch;
                while (lines.Count < 50 && (ch = reader.Read()) != -1)
                {
                    if (ch != '\n')
                    {
                        if (line.Length < 1024) line.Append((char)ch);
                        continue;
                    }
                    string current = line.ToString().TrimEnd('\r');
                    line.Clear();
                    if (index++ < start) continue;
                    if (!CanSend(current))
                    {
                        if (lines.Count != 0) break;
                        ++start;
                        continue;
                    }
                    lines.Add(current);
                }
            }
            if (lines.Count == 0 || start >= 100000) return;
            // A fresh NextClient installation can assign the UID after the launcher starts.
            // Never attach today's registry UID to another session's offline queue.
            if (sid == session && meta.uid.Length == 0) meta.uid = Uid();
            var batch = new Batch { session = sid, uid = meta.uid, build = meta.build, start = start, lines = lines };
            byte[] body = Json(batch);
            while (body.Length > 65536)
            {
                if (lines.Count < 2) return;
                lines.RemoveRange(lines.Count / 2, lines.Count - lines.Count / 2);
                body = Json(batch);
            }
            Post(body);
            meta.start = start + lines.Count;
            if (lines[lines.Count - 1].Split('\t')[1] == "exit")
            {
                File.Delete(file.FullName);
                File.Delete(path);
            }
            else WriteBytes(file.FullName, Json(meta));
        }

        private void SendPending()
        {
            string active = session + ".json";
            var pending = new DirectoryInfo(queue).GetFiles("*.json")
                .OrderByDescending(f => f.Name == active).ThenByDescending(f => f.LastWriteTimeUtc).Take(10);
            foreach (var file in pending)
            {
                try { Upload(file); }
                catch (SerializationException) { }
                catch (IOException) { }
                catch (UnauthorizedAccessException) { }
            }
        }

        // Called on a background worker. Connectivity must not block gameplay.
        public void Track(Process process)
        {
            if (!sharing || log == null) return;
            var clock = Stopwatch.StartNew();
            long next = 0;
            do
            {
                try
                {
                    if (!Allowed()) return;
                    SendPending();
                    if (live && clock.ElapsedMilliseconds >= next && !process.HasExited && ReadSetting(presence) == "Yes")
                    {
                        next = clock.ElapsedMilliseconds + 30000;
                        Post(Json(new Pulse { session = session }));
                    }
                }
                catch (Exception) { /* Keep unacknowledged batches for the next pass. */ }
            } while (!process.WaitForExit(15000));
            try
            {
                if (!Allowed()) return;
                File.AppendAllText(log, Marker("exit"), Utf8);
                SendPending();
            }
            catch (Exception) { /* Retry saved data next time the player opts in. */ }
        }
    }
}
