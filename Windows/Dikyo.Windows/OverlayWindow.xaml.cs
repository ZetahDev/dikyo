using System;
using System.Runtime.InteropServices;
using System.Windows;
using System.Windows.Interop;
namespace Dikyo.Windows;

public partial class OverlayWindow : Window
{
    public event Action? StopRequested, CancelRequested, CopyRequested, AcceptRequested, ReplaceRequested;
    public OverlayWindow()
    {
        InitializeComponent();
        SourceInitialized += (_,_) =>
        {
            IntPtr hwnd = new WindowInteropHelper(this).Handle;
            SetWindowLongPtr(hwnd,-20,new IntPtr(GetWindowLongPtr(hwnd,-20).ToInt64() | 0x08000000 | 0x80));
        };
    }
    public void Render(string message,string? text=null,bool stop=false,bool copy=false,bool accept=false,bool replace=false)
    {
        MessageText.Text=message; ResultText.Text=text??"";
        TextScroll.Visibility=text is null?Visibility.Collapsed:Visibility.Visible;
        StopButton.Visibility=stop?Visibility.Visible:Visibility.Collapsed;
        CopyButton.Visibility=copy?Visibility.Visible:Visibility.Collapsed;
        AcceptButton.Visibility=accept?Visibility.Visible:Visibility.Collapsed;
        ReplaceButton.Visibility=replace?Visibility.Visible:Visibility.Collapsed;
        if (!IsVisible) Show();
        UpdateLayout();
        var area=SystemParameters.WorkArea;
        Left=area.Left+(area.Width-ActualWidth)/2;
        Top=Math.Max(area.Top,area.Bottom-ActualHeight-18);
    }
    void StopClick(object sender,RoutedEventArgs e)=>StopRequested?.Invoke();
    void CancelClick(object sender,RoutedEventArgs e)=>CancelRequested?.Invoke();
    void CopyClick(object sender,RoutedEventArgs e)=>CopyRequested?.Invoke();
    void ReplaceClick(object sender,RoutedEventArgs e)=>ReplaceRequested?.Invoke();
    void AcceptClick(object sender,RoutedEventArgs e)=>AcceptRequested?.Invoke();
    [DllImport("user32.dll",EntryPoint="GetWindowLongPtrW")] static extern IntPtr GetWindowLongPtr(IntPtr hwnd,int index);
    [DllImport("user32.dll",EntryPoint="SetWindowLongPtrW")] static extern IntPtr SetWindowLongPtr(IntPtr hwnd,int index,IntPtr value);
}
