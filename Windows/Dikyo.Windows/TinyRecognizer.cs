using System;
using System.Collections.Generic;
using System.IO;
using System.Runtime.InteropServices;
using System.Text;
using System.Text.Json;
using System.Text.Json.Serialization;

namespace Dikyo.Windows;

public sealed class TinyRecognizer : IDisposable
{
    private const string Library = "tinyasr.dll";
    private readonly object gate = new();
    private IntPtr model;
    private bool disposed;
    private readonly string modelDirectory;

    public TinyRecognizer(string modelDirectory) => this.modelDirectory = modelDirectory;

    [DllImport(Library, CallingConvention = CallingConvention.Cdecl)]
    private static extern uint tinyasr_version();
    [DllImport(Library, CallingConvention = CallingConvention.Cdecl)]
    private static extern IntPtr tinyasr_load_file([MarshalAs(UnmanagedType.LPUTF8Str)] string asr,
        [MarshalAs(UnmanagedType.LPUTF8Str)] string vad, [Out] byte[] error, nuint length);
    [DllImport(Library, CallingConvention = CallingConvention.Cdecl)]
    private static extern int tinyasr_set_para_file(IntPtr model, [MarshalAs(UnmanagedType.LPUTF8Str)] string path,
        [Out] byte[] error, nuint length);
    [DllImport(Library, CallingConvention = CallingConvention.Cdecl)]
    private static extern void tinyasr_set_threads(IntPtr model, uint count);
    [DllImport(Library, CallingConvention = CallingConvention.Cdecl)]
    private static extern IntPtr tinyasr_file_new(IntPtr model, [MarshalAs(UnmanagedType.LPUTF8Str)] string language,
        uint beam, [Out] byte[] error, nuint length);
    [DllImport(Library, CallingConvention = CallingConvention.Cdecl)]
    private static extern void tinyasr_file_set_context(IntPtr file,
        [MarshalAs(UnmanagedType.LPUTF8Str)] string title, IntPtr desc, IntPtr caption, float score);
    [DllImport(Library, CallingConvention = CallingConvention.Cdecl)]
    private static extern void tinyasr_file_push(IntPtr file, [In] float[] pcm, nuint count);
    [DllImport(Library, CallingConvention = CallingConvention.Cdecl)]
    private static extern IntPtr tinyasr_file_next(IntPtr file);
    [DllImport(Library, CallingConvention = CallingConvention.Cdecl)]
    private static extern void tinyasr_file_finish(IntPtr file);
    [DllImport(Library, CallingConvention = CallingConvention.Cdecl)]
    private static extern void tinyasr_file_free(IntPtr file);
    [DllImport(Library, CallingConvention = CallingConvention.Cdecl)]
    private static extern void tinyasr_free(IntPtr model);

    private static string Error(byte[] error)
    {
        int length = Array.IndexOf(error, (byte)0);
        return Encoding.UTF8.GetString(error, 0, length < 0 ? error.Length : length);
    }

    private IntPtr Load()
    {
        ObjectDisposedException.ThrowIf(disposed, this);
        if (model != IntPtr.Zero) return model;
        string asr = Path.Combine(modelDirectory, "en-es-it-pt.tzf");
        string vad = Path.Combine(modelDirectory, "silero_vad.onnx");
        string para = Path.Combine(modelDirectory, "tinypar.tpar");
        if (!File.Exists(asr) || !File.Exists(vad) || !File.Exists(para))
            throw new InvalidOperationException("Faltan los modelos verificados. Ejecuta Windows/Bootstrap.ps1.");
        if (tinyasr_version() != 10) throw new InvalidOperationException("La DLL de TinyASR no coincide con la API esperada.");
        byte[] error = new byte[512];
        IntPtr loaded = tinyasr_load_file(asr, vad, error, (nuint)error.Length);
        if (loaded == IntPtr.Zero) throw new InvalidOperationException("TinyASR: " + Error(error));
        tinyasr_set_threads(loaded, 4);
        if (tinyasr_set_para_file(loaded, para, error, (nuint)error.Length) != 1)
        {
            tinyasr_free(loaded);
            throw new InvalidOperationException("TinyASR: " + Error(error));
        }
        model = loaded;
        return model;
    }

    public void Warm() { lock (gate) { _ = Load(); } }

    public string Transcribe(float[] pcm, string language, string vocabulary = "")
    {
        if (pcm.Length < 1600) return "";
        if (language is not ("es" or "en" or "pt" or "it")) throw new ArgumentException("Idioma no disponible.");
        lock (gate)
        {
            byte[] error = new byte[512];
            var file = tinyasr_file_new(Load(), language, 4, error, (nuint)error.Length);
            if (file == IntPtr.Zero) throw new InvalidOperationException(Error(error));
            try
            {
                if (!string.IsNullOrWhiteSpace(vocabulary))
                    tinyasr_file_set_context(file, vocabulary, IntPtr.Zero, IntPtr.Zero, 1.5f);
                var words = new List<RecognizedWord>();
                void Drain()
                {
                    IntPtr chunk;
                    while ((chunk = tinyasr_file_next(file)) != IntPtr.Zero)
                    {
                        string json = Marshal.PtrToStringUTF8(chunk) ?? "[]";
                        words.AddRange(JsonSerializer.Deserialize<List<RecognizedWord>>(json) ?? []);
                    }
                }
                for (int offset = 0; offset < pcm.Length;)
                {
                    int count = Math.Min(64000, pcm.Length - offset);
                    tinyasr_file_push(file, pcm.AsSpan(offset, count).ToArray(), (nuint)count);
                    Drain();
                    offset += count;
                }
                tinyasr_file_finish(file);
                Drain();
                return Render(words);
            }
            finally { tinyasr_file_free(file); }
        }
    }

    public static string Render(IEnumerable<RecognizedWord> words)
    {
        var result = new StringBuilder();
        foreach (var word in words)
        {
            if (string.IsNullOrEmpty(word.Text)) continue;
            if (result.Length > 0 && word.Join != true && !word.Text.StartsWith('\n') && result[^1] != '\n')
                result.Append(' ');
            result.Append(word.Text);
        }
        return result.ToString().Trim();
    }

    public void Dispose()
    {
        lock (gate)
        {
            if (disposed) return;
            disposed = true;
            if (model != IntPtr.Zero) { tinyasr_free(model); model = IntPtr.Zero; }
        }
    }
}

public sealed record RecognizedWord([property: JsonPropertyName("text")] string Text, [property: JsonPropertyName("join")] bool? Join);
