using System.Windows;
namespace Dikyo.Windows;

public partial class App : Application
{
    private AppInstanceLock? instanceLock;
    protected override void OnStartup(StartupEventArgs e)
    {
        instanceLock=AppInstanceLock.TryAcquire();
        if(instanceLock is null)
        {
            MessageBox.Show("Dikyo ya está abierto o no se pudo bloquear el almacenamiento local. Usa la instancia de la bandeja.","Dikyo",MessageBoxButton.OK,MessageBoxImage.Information);
            Shutdown(1);
            return;
        }
        base.OnStartup(e);
    }
    protected override void OnExit(ExitEventArgs e)
    {
        instanceLock?.Dispose();
        base.OnExit(e);
    }
}
