using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Globalization;
using System.IO;
using System.IO.MemoryMappedFiles;
using System.Text;
using System.Threading;
using System.Threading.Tasks;

namespace TBClientLauncher
{
    // One page-file-backed section per game process. Only the launcher performs network I/O.
    internal sealed class ModernCards : IDisposable
    {
        private const int Size = 8192;
        private readonly object gate = new object();
        private readonly Func<CancellationToken, ServerCard[]> load;
        private readonly CancellationTokenSource stop = new CancellationTokenSource();
        private MemoryMappedFile section;
        private MemoryMappedViewAccessor view;
        private Task worker;
        private bool disposed;
        private int sequence;
        private ServerCard[] previous;

        internal ModernCards() : this(ServerFeed.Load) { }
        internal ModernCards(Func<CancellationToken, ServerCard[]> loader) { load = loader; }

        internal void Attach(ProcessStartInfo info)
        {
            lock (gate)
            {
                if (disposed || section != null) throw new InvalidOperationException();
                string name = @"Local\TB240Cards" + Guid.NewGuid().ToString("N");
                section = MemoryMappedFile.CreateNew(name, Size, MemoryMappedFileAccess.ReadWrite);
                view = section.CreateViewAccessor(0, Size, MemoryMappedFileAccess.ReadWrite);
                Publish(ServerFeed.Defaults());
                info.EnvironmentVariables["TB240_CARDS"] = name;
                worker = Task.Run((Action)Refresh);
            }
        }

        private void Refresh()
        {
            var cancel = stop.Token;
            while (!cancel.IsCancellationRequested)
            {
                try
                {
                    var cards = load(cancel);
                    lock (gate)
                    {
                        if (disposed) return;
                        Publish(cards);
                    }
                }
                catch (OperationCanceledException) { return; }
                catch (Exception) { /* Retain the last complete snapshot on a failed refresh. */ }
                if (cancel.WaitHandle.WaitOne(30000)) return;
            }
        }

        // The source can shuffle on every response. Keep surviving endpoints in their
        // old slots wherever possible, including different ports on the same host.
        internal static ServerCard[] Arrange(ServerCard[] old, ServerCard[] fresh)
        {
            if (fresh == null || fresh.Length < 1 || fresh.Length > 4) throw new InvalidDataException();
            var result = new ServerCard[fresh.Length];
            var available = new HashSet<string>(StringComparer.Ordinal);
            foreach (var card in fresh)
                if (card == null || !ServerFeed.IsValidAddress(card.Address) || !available.Add(card.Address))
                    throw new InvalidDataException();
            if (old != null)
                for (int i = 0; i < result.Length && i < old.Length; i++)
                    if (available.Remove(old[i].Address))
                        result[i] = Array.Find(fresh, c => c.Address == old[i].Address);
            int slot = 0;
            foreach (var card in fresh)
                if (available.Remove(card.Address))
                {
                    while (result[slot] != null) slot++;
                    result[slot++] = card;
                }
            return result;
        }

        private static string Label(string value, int max)
        {
            // Reserve all record separators for the writer, even for a future alternate feed.
            var text = new StringBuilder(max);
            foreach (char c in value ?? "")
            {
                if (text.Length >= max) break;
                if (Char.IsControl(c) || Char.IsSurrogate(c) || c == '\u2028' || c == '\u2029' ||
                    Char.GetUnicodeCategory(c) == UnicodeCategory.Format) continue;
                text.Append(c);
            }
            return text.ToString();
        }

        private void Publish(ServerCard[] fresh)
        {
            var ordered = Arrange(previous, fresh);
            var text = new StringBuilder();
            foreach (var card in ordered)
            {
                text.Append(card.Address);
                if (!card.Online || card.Capacity < 1 || card.Capacity > 255 || card.Players < 0 ||
                    card.Players > card.Capacity || card.Ping < 0 || card.Ping > 65535)
                    text.Append("\t0\t0\t-1\t\t\n");
                else
                    text.AppendFormat(CultureInfo.InvariantCulture, "\t{0}\t{1}\t{2}\t{3}\t{4}\n",
                        card.Players, card.Capacity, card.Ping, Label(card.Name, 64), Label(card.Map, 40));
            }
            var data = Encoding.UTF8.GetBytes(text.ToString());
            if (data.Length > Size - 8) throw new InvalidDataException();
            // Single writer. A reader must see the same nonzero even sequence on both
            // sides of its bounded copy. Neither process waits for the other.
            if (sequence >= Int32.MaxValue - 1) sequence = 0;
            view.Write(0, ++sequence);
            Thread.MemoryBarrier();
            view.Write(4, data.Length);
            view.WriteArray(8, data, 0, data.Length);
            Thread.MemoryBarrier();
            view.Write(0, ++sequence);
            previous = ordered;
        }

        public void Dispose()
        {
            lock (gate)
            {
                if (disposed) return;
                disposed = true;
                stop.Cancel();
                if (view != null) view.Dispose();
                if (section != null) section.Dispose();
                if (worker == null) stop.Dispose();
                else worker.ContinueWith(t => stop.Dispose(), TaskScheduler.Default);
            }
        }
    }
}
