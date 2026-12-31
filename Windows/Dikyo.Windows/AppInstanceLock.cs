using System;
using System.IO;

namespace Dikyo.Windows;

/// <summary>One GUI process per user's app-data directory; file share is enforced by Windows.</summary>
internal sealed class AppInstanceLock : IDisposable
{
    private readonly FileStream stream;
    private AppInstanceLock(FileStream stream) => this.stream=stream;

    internal static AppInstanceLock? TryAcquire(string? directory=null)
    {
        try
        {
            directory??=Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData),"Dikyo");
            Directory.CreateDirectory(directory);
            var handle=new FileStream(Path.Combine(directory,"application.lock"),FileMode.OpenOrCreate,FileAccess.ReadWrite,FileShare.None);
            return new AppInstanceLock(handle);
        }
        catch(Exception ex) when(ex is IOException or UnauthorizedAccessException) { return null; }
    }
    public void Dispose()=>stream.Dispose();
}
