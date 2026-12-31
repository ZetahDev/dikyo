using System;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Threading;

namespace Dikyo.Windows;

public partial class HistoryWindow : Window
{
    private readonly HistoryStore store;
    private readonly UserSettings settings;
    private readonly Action save;
    private readonly DispatcherTimer refreshTimer;
    private bool ready;
    private sealed record Choice(int Days,string Label);

    internal HistoryWindow(HistoryStore store,UserSettings settings,Action save)
    {
        this.store=store; this.settings=settings; this.save=save;
        InitializeComponent();
        RetentionBox.ItemsSource=new[]{new Choice(1,"24 horas"),new Choice(7,"7 días"),new Choice(30,"30 días")};
        RetentionBox.DisplayMemberPath="Label"; RetentionBox.SelectedValuePath="Days";
        RetentionBox.SelectedValue=store.RetentionDays;
        EnabledBox.IsChecked=store.Enabled;
        ready=true;
        store.Prune();
        Refresh();
        refreshTimer=new DispatcherTimer { Interval=TimeSpan.FromSeconds(5) };
        refreshTimer.Tick+=(_,_)=>Refresh();
        refreshTimer.Start();
        Closed+=(_,_)=>refreshTimer.Stop();
    }
    private void Refresh()
    {
        var selected=(Rows.SelectedItem as HistoryEntry)?.Id;
        Rows.ItemsSource=store.Search(SearchBox.Text);
        if(selected is not null)
            foreach(var item in Rows.Items)
                if(item is HistoryEntry entry && entry.Id==selected) { Rows.SelectedItem=item; break; }
        RetentionBox.IsEnabled=store.Enabled;
        SearchBox.IsEnabled=store.Enabled;
        Status.Text=store.Message??(store.Enabled?$"{store.Entries.Count} dictados guardados":"Historial desactivado");
    }
    private void EnabledChanged(object sender,RoutedEventArgs e)
    {
        bool value=EnabledBox.IsChecked==true;
        if(!value && MessageBox.Show(this,"Se borrará todo el historial. ¿Continuar?","Desactivar historial",MessageBoxButton.YesNo,MessageBoxImage.Warning)!=MessageBoxResult.Yes)
        {
            EnabledBox.IsChecked=true; return;
        }
        store.SetEnabled(value); settings.HistoryEnabled=value; save(); Refresh();
    }
    private void RetentionChanged(object sender,SelectionChangedEventArgs e)
    {
        if(!ready || RetentionBox.SelectedValue is not int days) return;
        store.SetRetention(days); settings.HistoryRetentionDays=days; save(); Refresh();
    }
    private void SearchChanged(object sender,TextChangedEventArgs e) { if(ready) Refresh(); }
    private void ClearHistory(object sender,RoutedEventArgs e)
    {
        if(MessageBox.Show(this,"¿Borrar todos los dictados guardados?","Historial",MessageBoxButton.YesNo,MessageBoxImage.Warning)==MessageBoxResult.Yes)
        { store.Clear(); Refresh(); }
    }
    private void CopyEntry(object sender,RoutedEventArgs e)
    {
        if(Rows.SelectedItem is not HistoryEntry entry) return;
        try { Clipboard.SetText(entry.Text); }
        catch(System.Runtime.InteropServices.ExternalException) { Status.Text="No se pudo copiar. Intenta de nuevo."; }
    }
    private void DeleteEntry(object sender,RoutedEventArgs e)
    {
        if(Rows.SelectedItem is HistoryEntry entry) { store.Remove(entry.Id); Refresh(); }
    }
}
