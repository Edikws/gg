using System;
using System.Collections;
using System.Collections.Generic;
using System.Diagnostics;
using System.Globalization;
using System.IO;
using System.Net;
using System.Net.Cache;
using System.Security.Cryptography;
using System.Text;
using System.Text.RegularExpressions;
using System.Threading;
using System.Web.Script.Serialization;

namespace TBClientLauncher
{
    internal sealed class NoReleaseException : IOException
    {
        internal NoReleaseException(Exception inner)
            : base("Для TBClient 2.4.0 пока нет доступного выпуска.", inner) { }
    }

    // The caller holds the launcher mutex. Run on a worker thread before starting the game.
    internal sealed class PackUpdater
    {
        private const string Feed = "https://gc.top-boost.net/tb/menu-240";
        private static readonly UTF8Encoding Utf8 = new UTF8Encoding(false, true);
        private readonly string root, work, pending, counter;
        private readonly byte[] entropy;
        private readonly Action<string, string, long, long> progress;
        private readonly CancellationToken cancel;
        private PackTrust trust;

        public PackUpdater(string game, Action<string, string, long, long> progress, CancellationToken cancel)
        {
            root = Path.GetFullPath(game).TrimEnd(Path.DirectorySeparatorChar, Path.AltDirectorySeparatorChar);
            work = Path.Combine(root, ".tbpack-work");
            pending = Path.Combine(work, "pending");
            counter = Path.Combine(root, "tb-pack-revision.txt");
            entropy = Utf8.GetBytes(PackTrust.Channel + "|" + root.ToUpperInvariant());
            this.progress = progress ?? delegate { };
            this.cancel = cancel;
        }

        public int Run(bool checkOnly)
        {
            return RunCore(checkOnly, Receive);
        }

        // Invoked only by Test-TBLauncher.ps1. Supply bytes instead of using HTTPS,
        // retaining all production signature, channel, path, digest and recovery checks.
        internal static int TestInstall(string folder, byte[] envelope, byte[] menu)
        {
            string local = Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData);
            string full = Path.GetFullPath(folder);
            if (String.IsNullOrEmpty(local) ||
                !String.Equals(Path.GetDirectoryName(full), local, StringComparison.OrdinalIgnoreCase) ||
                !Regex.IsMatch(Path.GetFileName(full), @"\ATBLauncher-Test-240-[0-9a-f]{32}\z") ||
                File.Exists(Path.Combine(full, "cstrike.exe")))
                throw new InvalidOperationException("Required an isolated launcher test folder.");
            if (envelope == null || envelope.Length > 131072 || menu == null ||
                menu.Length == 0 || menu.Length > PackTrust.MaxMenuSize)
                throw new InvalidDataException("Invalid test input size.");
            var updater = new PackUpdater(full, null, CancellationToken.None);
            return updater.RunCore(true, delegate(PackEntry entry, Stream output, long offset, long total)
            {
                byte[] bytes = entry == null ? envelope : menu;
                if (entry != null && bytes.Length != entry.Size)
                    throw new InvalidDataException("Incorrect menu size.");
                output.Write(bytes, 0, bytes.Length);
            });
        }

        private int RunCore(bool checkOnly, Action<PackEntry, Stream, long, long> receive)
        {
            // A missing trust root, invalid counter or unresolved transaction always blocks launch.
            trust = new PackTrust(root);
            Recover();
            int current = ReadCounter();
            try
            {
                cancel.ThrowIfCancellationRequested();
                ClearStage();
                progress("check", "", 0, 0);
                byte[] envelope;
                using (var buffer = new MemoryStream())
                {
                    receive(null, buffer, 0, 0);
                    envelope = buffer.ToArray();
                }
                cancel.ThrowIfCancellationRequested();
                progress("verify", "release.json", 0, 0);
                PackManifest pack = trust.Read(envelope);
                if (pack.Revision < current) throw new InvalidDataException("Сервер предложил устаревшую ревизию.");
                if (pack.Revision > current)
                {
                    Install(pack, envelope, current, receive);
                    current = pack.Revision;
                }
                progress("current", Number(current), 0, 0);
            }
            catch (Exception error)
            {
                Recover();
                current = ReadCounter();
                cancel.ThrowIfCancellationRequested();
                if (checkOnly || error is OperationCanceledException) throw;
                string reason = error.Message.Replace('\r', ' ').Replace('\n', ' ');
                progress(error is NoReleaseException ? "unpublished" : "offline", reason.Substring(0, Math.Min(140, reason.Length)), 0, 0);
            }
            finally
            {
                // Never remove a journal or its backups on a failed recovery.
                try { if (!trust.Exists(pending, false)) ClearStage(); }
                catch (IOException) { }
                catch (UnauthorizedAccessException) { }
            }
            cancel.ThrowIfCancellationRequested();
            return current;
        }

        private static string Number(int n)
        {
            return n.ToString(CultureInfo.InvariantCulture);
        }

        private string Stage(string name)
        {
            return Path.Combine(work, name);
        }

        private string Digest(string path)
        {
            return trust.Exists(path, false) ? PackTrust.Digest(path) : "-";
        }

        private void VerifyFile(string path, PackEntry entry)
        {
            if (Digest(path) != entry.Sha256 || new FileInfo(path).Length != entry.Size)
                throw new InvalidDataException("Файл не прошёл проверку. " + entry.Path);
        }

        private byte[] ReadSmall(string path, int limit)
        {
            if (!trust.Exists(path, false)) throw new FileNotFoundException("Отсутствует файл " + Path.GetFileName(path));
            using (var input = File.OpenRead(path))
            {
                if (input.Length > limit) throw new InvalidDataException("Превышен размер файла " + Path.GetFileName(path));
                byte[] data = new byte[(int)input.Length];
                for (int pos = 0; pos < data.Length; )
                {
                    int n = input.Read(data, pos, data.Length - pos);
                    if (n == 0) throw new EndOfStreamException();
                    pos += n;
                }
                return data;
            }
        }

        private FileStream CreateNew(string path)
        {
            if (trust.Exists(path, false)) throw new IOException("Временный файл уже существует.");
            return new FileStream(path, FileMode.CreateNew, FileAccess.Write, FileShare.None);
        }

        private void WriteNew(string path, byte[] data)
        {
            using (var output = CreateNew(path))
            {
                output.Write(data, 0, data.Length);
                output.Flush(true);
            }
        }

        private int ReadCounter()
        {
            string value = Utf8.GetString(ReadSmall(counter, 32)).TrimStart((char)0xFEFF).Trim();
            int revision;
            if (!Regex.IsMatch(value, @"\A(?:0|[1-9][0-9]{0,9})\z") ||
                !int.TryParse(value, NumberStyles.None, CultureInfo.InvariantCulture, out revision))
                throw new InvalidDataException("Некорректный номер ревизии в tb-pack-revision.txt.");
            return revision;
        }

        // Only the manifest and content-addressed blobs can be fetched. No URL from a manifest is used.
        private void Receive(PackEntry entry, Stream output, long offset, long total)
        {
            bool manifest = entry == null;
            int limit = manifest ? 131072 : entry.Size;
            string url = Feed + (manifest ? "/release.json" : "/files/" + entry.Sha256 + ".bin");
            ServicePointManager.SecurityProtocol = SecurityProtocolType.Tls12;
            var request = WebRequest.CreateHttp(url);
            request.AllowAutoRedirect = false;
            request.Timeout = 6000;
            request.ReadWriteTimeout = 8000;
            request.CachePolicy = new RequestCachePolicy(RequestCacheLevel.NoCacheNoStore);
            cancel.ThrowIfCancellationRequested();
            using (cancel.Register(request.Abort))
            {
                HttpWebResponse response;
                try { response = (HttpWebResponse)request.GetResponse(); }
                catch (WebException ex)
                {
                    var http = ex.Response as HttpWebResponse;
                    bool paused = manifest && http != null && http.StatusCode == HttpStatusCode.NotFound;
                    if (ex.Response != null) ex.Response.Close();
                    cancel.ThrowIfCancellationRequested();
                    if (paused) throw new NoReleaseException(ex);
                    throw;
                }
                using (response)
                {
                    if (response.StatusCode != HttpStatusCode.OK || response.ContentLength > limit ||
                        (!manifest && response.ContentLength >= 0 && response.ContentLength != limit))
                        throw new InvalidDataException("Неверный ответ сервера или размер файла.");
                    var watch = Stopwatch.StartNew();
                    long nextTick = 0;
                    var buffer = new byte[65536];
                    using (var stream = response.GetResponseStream())
                    {
                        if (stream == null) throw new EndOfStreamException();
                        int n;
                        while ((n = stream.Read(buffer, 0, buffer.Length)) != 0)
                        {
                            cancel.ThrowIfCancellationRequested();
                            if (output.Length + n > limit || watch.Elapsed.TotalSeconds > (manifest ? 12 : 180))
                                throw new InvalidDataException("Превышен лимит времени или размера загрузки.");
                            output.Write(buffer, 0, n);
                            if (!manifest && watch.ElapsedMilliseconds >= nextTick)
                            {
                                progress("download", entry.Path, offset + output.Length, total);
                                nextTick = watch.ElapsedMilliseconds + 65;
                            }
                        }
                    }
                }
            }
            cancel.ThrowIfCancellationRequested();
            if (!manifest && output.Length != limit) throw new EndOfStreamException("Файл загружен не полностью.");
        }

        private void Install(PackManifest pack, byte[] envelope, int current,
            Action<PackEntry, Stream, long, long> receive)
        {
            var old = new string[pack.Files.Count];
            var changed = new List<int>();
            long total = 0;
            for (int i = 0; i < old.Length; i++)
            {
                cancel.ThrowIfCancellationRequested();
                PackEntry entry = pack.Files[i];
                progress("verify", entry.Path, i, old.Length);
                old[i] = Digest(trust.Target(entry.Path));
                if (old[i] == entry.Sha256) continue;
                changed.Add(i);
                total += entry.Size;
            }

            if (trust.Exists(work, true)) throw new IOException("Обновление уже началось.");
            Directory.CreateDirectory(work);
            long done = 0;
            foreach (int i in changed)
            {
                cancel.ThrowIfCancellationRequested();
                PackEntry entry = pack.Files[i];
                string path = Stage("new-" + Number(i));
                progress("download", entry.Path, done, total);
                using (var output = CreateNew(path))
                {
                    receive(entry, output, done, total);
                    output.Flush(true);
                }
                VerifyFile(path, entry);
                done += entry.Size;
                progress("download", entry.Path, done, total);
            }

            // Keep recovery records scoped to this channel, game folder and Windows account.
            if (ReadCounter() != current) throw new IOException("Во время загрузки изменилась ревизия игры.");
            var record = new Dictionary<string, object> {
                { "from", current }, { "envelope", Convert.ToBase64String(envelope) }, { "old", old }
            };
            byte[] plain = Utf8.GetBytes(new JavaScriptSerializer().Serialize(record));
            WriteNew(Stage("counter"), Utf8.GetBytes(Number(pack.Revision)));
            WriteNew(Stage("prepare"), ProtectedData.Protect(plain, entropy, DataProtectionScope.CurrentUser));
            cancel.ThrowIfCancellationRequested();
            progress("install", "", 0, changed.Count);
            cancel.ThrowIfCancellationRequested();

            // From here until commit, finish the transaction even if cancellation is requested.
            File.Move(Stage("prepare"), pending);
            foreach (int i in changed)
            {
                PackEntry entry = pack.Files[i];
                string target = trust.Target(entry.Path);
                string staged = Stage("new-" + Number(i));
                if (Digest(target) != old[i]) throw new IOException("Игровой файл изменился во время загрузки. " + entry.Path);
                VerifyFile(staged, entry);
                if (old[i] == "-")
                {
                    Directory.CreateDirectory(Path.GetDirectoryName(target));
                    if (trust.Exists(target, false)) throw new IOException("На месте нового файла обнаружен другой файл.");
                    File.Move(staged, target);
                }
                else
                {
                    string backup = Stage("old-" + Number(i));
                    if (trust.Exists(backup, false)) throw new IOException("Резервная копия уже существует.");
                    File.Replace(staged, target, backup);
                }
            }
            foreach (PackEntry entry in pack.Files) VerifyFile(trust.Target(entry.Path), entry);
            if (ReadCounter() != current || trust.Exists(Stage("prior"), false))
                throw new IOException("Конфликт версий игры.");
            File.Replace(Stage("counter"), counter, Stage("prior"));
            File.Delete(pending);
        }

        // Re-verify the original signed envelope on recovery. Prior hashes are the only per-file
        // local data in the journal; no source or destination path is read from local metadata.
        private void Recover()
        {
            if (!trust.Exists(pending, false)) return;
            progress("recover", "", 0, 0);
            byte[] plain = ProtectedData.Unprotect(ReadSmall(pending, 524288), entropy, DataProtectionScope.CurrentUser);
            var serializer = new JavaScriptSerializer { MaxJsonLength = 524288, RecursionLimit = 8 };
            var record = serializer.DeserializeObject(Utf8.GetString(plain)) as IDictionary<string, object>;
            object value, rawEnvelope, rawOld;
            if (record == null || record.Count != 3 ||
                !record.TryGetValue("from", out value) || !(value is int) ||
                !record.TryGetValue("envelope", out rawEnvelope) || !(rawEnvelope is string) ||
                !record.TryGetValue("old", out rawOld) || !(rawOld is IList))
                throw new InvalidDataException("Повреждён журнал восстановления TBClient.");
            int previous = (int)value;
            var old = (IList)rawOld;
            PackManifest pack = trust.Read(Convert.FromBase64String((string)rawEnvelope));
            if (previous < 0 || previous >= pack.Revision || old.Count != pack.Files.Count)
                throw new InvalidDataException("Журнал восстановления не совпадает с пакетом.");
            foreach (object digest in old)
            {
                if (!(digest is string) || !Regex.IsMatch((string)digest, @"\A(?:-|[a-f0-9]{64})\z"))
                    throw new InvalidDataException("Повреждена контрольная сумма в журнале восстановления.");
            }

            if (!trust.Exists(counter, false) && trust.Exists(Stage("prior"), false))
                File.Move(Stage("prior"), counter);
            int revision = ReadCounter();
            if (revision != previous && revision != pack.Revision)
                throw new InvalidDataException("Установленная ревизия не совпадает с журналом восстановления.");

            for (int i = old.Count - 1; i >= 0; i--)
            {
                PackEntry entry = pack.Files[i];
                string target = trust.Target(entry.Path);
                if (revision == pack.Revision)
                {
                    VerifyFile(target, entry);
                    continue;
                }
                string had = (string)old[i];
                string live = Digest(target);
                if (live == had) continue;
                if (live != "-" && live != entry.Sha256)
                    throw new InvalidDataException("Файл изменён вне лаунчера. " + entry.Path);
                if (had == "-")
                {
                    File.Delete(target);
                }
                else
                {
                    string backup = Stage("old-" + Number(i));
                    if (Digest(backup) != had)
                        throw new InvalidDataException("Не найдена или повреждена резервная копия файла " + entry.Path);
                    if (live == "-") File.Move(backup, target);
                    else
                    {
                        string discard = Stage("undo-" + Number(i));
                        if (trust.Exists(discard, false)) throw new IOException("Конфликт временных файлов при восстановлении.");
                        File.Replace(backup, target, discard);
                    }
                }
                if (Digest(target) != had) throw new IOException("Не удалось восстановить " + entry.Path);
            }
            File.Delete(pending);
        }

        private void ClearStage()
        {
            if (!trust.Exists(work, true)) return;
            if (trust.Exists(pending, false)) throw new IOException("Ожидается восстановление файлов.");
            string[] files = Directory.GetFileSystemEntries(work);
            foreach (string file in files)
            {
                if (!Regex.IsMatch(Path.GetFileName(file), @"\A(?:(?:new|old|undo)-[0-9]{1,3}|prepare|counter|prior)\z") ||
                    !trust.Exists(file, false)) throw new IOException("Неизвестный файл в .tbpack-work.");
            }
            foreach (string file in files) File.Delete(file);
            Directory.Delete(work, false);
        }
    }
}
