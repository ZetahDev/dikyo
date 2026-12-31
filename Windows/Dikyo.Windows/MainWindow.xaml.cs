using System;
using System.ComponentModel;
using System.Diagnostics;
using System.IO;
using System.Linq;
using System.Media;
using System.Threading;
using System.Threading.Tasks;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Threading;
using Forms = System.Windows.Forms;

namespace Dikyo.Windows;

public partial class MainWindow : Window
{
    private readonly UserSettings settings = UserSettings.Load();
    private readonly AudioCapture audio = new();
    private readonly AudioCapture previewAudio = new();
    private readonly DispatcherTimer microphoneTimer = new() { Interval=TimeSpan.FromMilliseconds(100) };
    private MicrophonePreviewState previewState;
    private Guid previewId;
    private long previewStarted, refreshedAt;
    private bool refreshingMicrophones, microphoneDisconnected;
    private Choice[] microphoneChoices=[];
    private readonly OutputDucking output = new();
    private readonly TinyRecognizer recognizer = new(Path.Combine(AppContext.BaseDirectory,"Models"));
    private readonly OverlayWindow overlay = new();
    private readonly Forms.NotifyIcon tray;
    private HotKey? hotkey;
    private InsertionTarget? target;
    private CancellationTokenSource? work;
    private Guid captureId;
    private CancellationTokenSource? observation;
    private VocabularyEntry? pending;
    private string last = "";
    private bool ready, recording, busy, closing, capturing;
    private sealed record Choice(string Value,string Label);
    private sealed record Row(VocabularyEntry Entry,string Display);

    public MainWindow()
    {
        InitializeComponent();
        LanguageBox.ItemsSource=new[]{new Choice("es","Español"),new Choice("en","English"),new Choice("pt","Português"),new Choice("it","Italiano")};
        LanguageBox.DisplayMemberPath="Label"; LanguageBox.SelectedValuePath="Value"; LanguageBox.SelectedValue=settings.Language;
        MicrophoneBox.DisplayMemberPath="Label"; MicrophoneBox.SelectedValuePath="Value";
        settings.MicrophoneDeviceId??=MicrophoneDevices.SystemDefault;
        RefreshMicrophones();
        microphoneTimer.Tick+=(_,_)=>MicrophoneTick();
        microphoneTimer.Start();
        previewAudio.UnexpectedStop+=(id,error)=>Dispatcher.BeginInvoke(new Action(()=>{
            if(previewState==MicrophonePreviewState.Listening && previewId==id)
                _=StopMicrophonePreview("El micrófono dejó de responder. Reconéctalo e intenta de nuevo.");
        }));
        AutoInsertBox.IsChecked=settings.AutoInsert; SoundBox.IsChecked=settings.Sound; LearnBox.IsChecked=settings.LearnCorrections;
        DuckAudioBox.IsChecked=settings.DuckAudio;
        DuckPercentBox.ItemsSource=new[]{5,15,30,50};
        DuckPercentBox.SelectedItem=new[]{5,15,30,50}.Contains(settings.DuckPercent)?settings.DuckPercent:15;
        DuckPercentBox.IsEnabled=settings.DuckAudio;
        UpdateVocabulary(); UpdateHotkeyLabel();
        audio.UnexpectedStop+=(id,error)=>Dispatcher.BeginInvoke(new Action(()=>CaptureInterrupted(id,error)));
        overlay.StopRequested+=Toggle; overlay.CancelRequested+=Cancel; overlay.CopyRequested+=Copy; overlay.AcceptRequested+=Accept;
        tray=new Forms.NotifyIcon { Text="Dikyo", Icon=new System.Drawing.Icon(Application.GetResourceStream(new Uri("pack://application:,,,/Assets/Dikyo.ico")).Stream), Visible=true };
        tray.DoubleClick+=(_,_)=>Dispatcher.Invoke(ShowSettings);
        var menu=new Forms.ContextMenuStrip();
        menu.Items.Add("Dictar / detener",null,(_,_)=>Dispatcher.Invoke(Toggle));
        menu.Items.Add("Configuración",null,(_,_)=>Dispatcher.Invoke(ShowSettings));
        menu.Items.Add("Salir",null,(_,_)=>Dispatcher.Invoke(Quit));
        tray.ContextMenuStrip=menu;
        SourceInitialized+=(_,_)=>{
            hotkey=new HotKey(this,Toggle,()=>{if(recording) Cancel();});
            if(!hotkey.Register(settings.HotKeyModifiers,settings.HotKeyCode)) StatusText.Text="Atajo ocupado. Cambia la combinación en Configuración.";
        };
        Deactivated+=(_,_)=>{ CancelHotkeyCapture(); _=StopMicrophonePreview("Prueba finalizada."); };
        ready=true; UpdateMicrophoneControls();
        Loaded+=async(_,_)=>{
            try { await Task.Run(recognizer.Warm); if(!recording&&!busy) StatusText.Text="Motor listo. Usa el atajo en cualquier campo editable."; }
            catch(Exception ex) { StatusText.Text=ex.Message; }
        };
    }

    private void ShowSettings() { RefreshMicrophones(); Show(); WindowState=WindowState.Normal; Activate(); }
    private void HideSettings(object sender,RoutedEventArgs e) { CancelHotkeyCapture(); _=StopMicrophonePreview("Prueba finalizada."); Hide(); }
    protected override void OnClosing(CancelEventArgs e)
    {
        if(!closing) { e.Cancel=true; CancelHotkeyCapture(); _=StopMicrophonePreview("Prueba finalizada."); Hide(); }
        base.OnClosing(e);
    }
    private async void Quit()
    {
        if(closing)return;
        closing=true;
        Cancel();
        microphoneTimer.Stop();
        await StopMicrophonePreview("Prueba finalizada.");
        while(busy || previewState!=MicrophonePreviewState.Idle) await Task.Delay(50);
        output.Dispose(); previewAudio.Dispose(); audio.Dispose(); recognizer.Dispose(); hotkey?.Dispose(); tray.Dispose(); overlay.Close();
        Close(); Application.Current.Shutdown();
    }
    private void Dictate_Click(object sender,RoutedEventArgs e)=>Toggle();
    private async void Toggle()
    {
        if(closing||busy||capturing) return;
        if(previewState!=MicrophonePreviewState.Idle)
        {
            MicrophoneMessage.Text="Detén la prueba antes de dictar.";
            return;
        }
        if(!recording)
        {
            observation?.Cancel(); pending=null; last="";
            target=InsertionTarget.Capture();
            try
            {
                RefreshMicrophones();
                if(microphoneDisconnected) throw new InvalidOperationException("El micrófono seleccionado no está conectado. Elige otro.");
                if(settings.DuckAudio) output.Begin(Math.Clamp(settings.DuckPercent,5,50)/100f);
                captureId=audio.Start(settings.MicrophoneDeviceId); recording=true; UpdateMicrophoneControls(); work=new CancellationTokenSource();
                bool escapeAvailable=hotkey?.SetEscapeEnabled(true)==true;
                if(settings.Sound) SystemSounds.Asterisk.Play();
                StatusText.Text="Grabando…"; DictateButton.Content="Detener";
                overlay.Render(escapeAvailable?"Escuchando… · Esc para cancelar":"Escuchando…",stop:true);
                _=LimitRecordingAsync(work.Token);
            }
            catch(Exception ex) { output.End(); hotkey?.SetEscapeEnabled(false); StatusText.Text=ex.Message; overlay.Render(ex.Message); }
            return;
        }
        if(audio.HasInterrupted(captureId)) { CaptureInterrupted(captureId,null); return; }
        recording=false; busy=true; UpdateMicrophoneControls(); hotkey?.SetEscapeEnabled(false); DictateButton.Content="Dictar";
        var token=work?.Token??CancellationToken.None;
        StatusText.Text="Transcribiendo…"; overlay.Render("Transcribiendo localmente…");
        try
        {
            float[] pcm;
            try { pcm=await audio.StopAsync(); }
            finally { output.End(); }
            if(settings.Sound) SystemSounds.Beep.Play();
            string language=settings.Language;
            var vocabulary=settings.Vocabulary.ToArray();
            string result=await Task.Run(()=>VocabularyRules.Apply(vocabulary,recognizer.Transcribe(pcm,language,VocabularyRules.Hints(vocabulary))));
            token.ThrowIfCancellationRequested();
            last=result;
            if(string.IsNullOrWhiteSpace(result)) { overlay.Render("No se reconoció voz."); StatusText.Text="No se reconoció voz."; return; }
            if(settings.AutoInsert && target is not null)
            {
                var outcome=await target.PasteAsync(result,settings.LearnCorrections,token);
                if(outcome.Outcome==PasteOutcome.Inserted)
                {
                    StatusText.Text="Texto insertado.";
                    overlay.Hide();
                    if(outcome.Scope is not null) _=ObserveAsync(target,outcome.Scope,settings.ObservationSeconds);
                    return;
                }
                var message=outcome.Outcome==PasteOutcome.Unverified
                    ?"No se pudo verificar la inserción. Comprueba el campo antes de copiar."
                    :"No se insertó automáticamente. Puedes copiar el texto.";
                StatusText.Text=message; overlay.Render(message,last,copy:true);
            }
            else { StatusText.Text="Texto listo."; overlay.Render("Texto listo para copiar.",last,copy:true); }
        }
        catch(OperationCanceledException) { overlay.Hide(); StatusText.Text="Cancelado."; }
        catch(Exception ex) { StatusText.Text=ex.Message; overlay.Render(ex.Message,last.Length==0?null:last,copy:last.Length>0); }
        finally { busy=false; UpdateMicrophoneControls(); work?.Cancel(); work?.Dispose(); work=null; }
    }
    private async Task LimitRecordingAsync(CancellationToken token)
    {
        var id=captureId;
        var started=Stopwatch.GetTimestamp();
        try
        {
            while(true)
            {
                await Task.Delay(250,token);
                if(!recording || closing || captureId!=id) return;
                if(audio.HasInterrupted(id)) { CaptureInterrupted(id,null); return; }
                if(Stopwatch.GetElapsedTime(started)>=TimeSpan.FromMinutes(5)) { Toggle(); return; }
            }
        }
        catch(OperationCanceledException) { }
    }
    private async void Cancel()
    {
        observation?.Cancel(); pending=null; work?.Cancel();
        if(recording)
        {
            recording=false; busy=true; hotkey?.SetEscapeEnabled(false);
            try { await audio.StopAsync(); } catch(Exception) { }
            finally { output.End(); busy=false; UpdateMicrophoneControls(); work?.Dispose(); work=null; }
            if(settings.Sound) SystemSounds.Beep.Play();
        }
        DictateButton.Content="Dictar"; StatusText.Text="Cancelado."; overlay.Hide();
    }
    private async void CaptureInterrupted(Guid id, Exception? error)
    {
        // Ignore late events from earlier recordings or an intentional stop/cancel.
        if(!recording || captureId!=id) return;
        recording=false; busy=true; captureId=Guid.Empty;
        work?.Cancel();
        hotkey?.SetEscapeEnabled(false);
        output.End();
        target=null; last="";
        DictateButton.Content="Dictar";
        var message="El micrófono se desconectó o dejó de responder. Intenta dictar de nuevo.";
        if(error is not null) message+=" "+error.Message;
        StatusText.Text=message;
        overlay.Render(message);
        try { await audio.StopAsync(); } catch(Exception) { }
        finally { busy=false; UpdateMicrophoneControls(); work?.Dispose(); work=null; }
    }

    private void RefreshMicrophones()
    {
        if(closing) return;
        try
        {
            var devices=MicrophoneDevices.Available();
            var choices=new[]{new Choice(MicrophoneDevices.SystemDefault,MicrophoneDevices.DefaultLabel)}
                .Concat(devices.Select(device=>new Choice(device.Id,device.Name))).ToList();
            bool disconnected=!string.IsNullOrEmpty(settings.MicrophoneDeviceId) &&
                !devices.Any(d=>d.Id.Equals(settings.MicrophoneDeviceId,StringComparison.OrdinalIgnoreCase));
            if(disconnected) choices.Add(new Choice(settings.MicrophoneDeviceId,"Micrófono desconectado"));
            if(!microphoneChoices.SequenceEqual(choices))
            {
                refreshingMicrophones=true;
                try
                {
                    microphoneChoices=choices.ToArray();
                    MicrophoneBox.ItemsSource=microphoneChoices;
                    MicrophoneBox.SelectedValue=microphoneChoices.FirstOrDefault(c=>c.Value.Equals(settings.MicrophoneDeviceId,StringComparison.OrdinalIgnoreCase))?.Value;
                }
                finally { refreshingMicrophones=false; }
            }
            if(disconnected)
            {
                if(previewState==MicrophonePreviewState.Listening)
                    _=StopMicrophonePreview("El micrófono seleccionado se desconectó.");
                else if(!microphoneDisconnected) MicrophoneMessage.Text="El micrófono seleccionado se desconectó. Elige otro o reconéctalo.";
            }
            else if(microphoneDisconnected) MicrophoneMessage.Text="Micrófono disponible. Puedes comprobar su nivel.";
            microphoneDisconnected=disconnected;
        }
        catch(Exception)
        {
            MicrophoneMessage.Text="No se pudo consultar la lista de micrófonos.";
        }
        UpdateMicrophoneControls();
    }

    private void MicrophoneChanged(object sender,SelectionChangedEventArgs e)
    {
        if(!ready || refreshingMicrophones || recording || busy || previewState!=MicrophonePreviewState.Idle) return;
        if(MicrophoneBox.SelectedValue is string selected)
        {
            settings.MicrophoneDeviceId=selected;
            Save();
            RefreshMicrophones();
        }
    }

    private void UpdateMicrophoneControls()
    {
        bool available=MicrophonePreviewPolicy.MayStart(previewState,!recording&&!busy&&!closing);
        MicrophoneBox.IsEnabled=available;
        MicrophonePreviewButton.IsEnabled=(available&&!microphoneDisconnected)||previewState==MicrophonePreviewState.Listening;
        MicrophonePreviewButton.Content=previewState switch
        {
            MicrophonePreviewState.Listening=>"Detener",
            MicrophonePreviewState.Stopping=>"Deteniendo…",
            _=>"Probar micrófono"
        };
        DictateButton.IsEnabled=previewState==MicrophonePreviewState.Idle;
    }

    private async void ToggleMicrophonePreview(object sender,RoutedEventArgs e)
    {
        if(previewState==MicrophonePreviewState.Listening)
        {
            await StopMicrophonePreview("Prueba finalizada."); return;
        }
        if(!MicrophonePreviewPolicy.MayStart(previewState,!recording&&!busy&&!closing)) return;
        RefreshMicrophones();
        try
        {
            previewId=previewAudio.Start(settings.MicrophoneDeviceId,preview:true);
            previewStarted=Stopwatch.GetTimestamp();
            previewState=MicrophonePreviewState.Listening;
            MicrophoneMessage.Text="Habla normalmente. Solo se calcula el nivel de entrada.";
        }
        catch(Exception ex)
        {
            MicrophoneMessage.Text="No se pudo abrir el micrófono. Comprueba el acceso en Configuración de privacidad de Windows. "+ex.Message;
        }
        UpdateMicrophoneControls();
    }

    private async Task StopMicrophonePreview(string message)
    {
        if(previewState!=MicrophonePreviewState.Listening) return;
        previewState=MicrophonePreviewState.Stopping;
        previewId=Guid.Empty;
        MicrophoneLevel.Value=0;
        UpdateMicrophoneControls();
        try { await previewAudio.StopAsync(); }
        catch(Exception) { }
        finally
        {
            previewState=MicrophonePreviewState.Idle;
            MicrophoneMessage.Text=message;
            UpdateMicrophoneControls();
        }
    }

    private void MicrophoneTick()
    {
        if(closing)return;
        if(IsVisible && Stopwatch.GetElapsedTime(refreshedAt)>=TimeSpan.FromSeconds(1))
        {
            refreshedAt=Stopwatch.GetTimestamp();
            RefreshMicrophones();
        }
        if(previewState!=MicrophonePreviewState.Listening) return;
        if(previewAudio.HasInterrupted(previewId))
            _=StopMicrophonePreview("Se perdió la señal del micrófono. Intenta de nuevo.");
        else if(MicrophonePreviewPolicy.Expired(Stopwatch.GetElapsedTime(previewStarted)))
            _=StopMicrophonePreview("Prueba finalizada (30 segundos).");
        else MicrophoneLevel.Value=previewAudio.MeterLevel;
    }

    private void Copy()
    {
        if(last.Length==0)return;
        try { Clipboard.SetText(last); overlay.Render("Copiado.",last,copy:true); }
        catch(System.Runtime.InteropServices.ExternalException) { overlay.Render("Portapapeles ocupado. Intenta de nuevo.",last,copy:true); }
    }
    private async Task ObserveAsync(InsertionTarget field,CorrectionScope scope,int seconds)
    {
        var cancellation=new CancellationTokenSource();
        observation=cancellation;
        VocabularyEntry? candidate=null;
        int stable=0;
        try
        {
            for(int i=0;i<Math.Clamp(seconds,5,30)*2;i++)
            {
                await Task.Delay(500,cancellation.Token);
                var fragment=field.ReadCorrection(scope);
                if(fragment is null) break;
                var suggestion=VocabularyRules.SuggestCorrection(scope.Original,fragment);
                stable=suggestion is not null && suggestion==candidate?stable+1:0;
                candidate=suggestion;
                if(candidate is not null && stable>=2) break;
            }
            if(candidate is null || recording || busy || closing || !settings.LearnCorrections) return;
            pending=candidate;
            overlay.Render("¿Añadir esta corrección al diccionario?",candidate.SpokenForm+" → "+candidate.Spelling,accept:true);
        }
        catch(OperationCanceledException) { }
        finally { if(observation==cancellation) observation=null; cancellation.Dispose(); }
    }
    private void Accept()
    {
        if(pending is null)return;
        SaveEntry(pending); pending=null; overlay.Hide();
    }
    private void SaveEntry(VocabularyEntry entry)
    {
        settings.Vocabulary.RemoveAll(e=>e.SpokenForm.Equals(entry.SpokenForm,StringComparison.OrdinalIgnoreCase));
        settings.Vocabulary.Add(entry); Save(); UpdateVocabulary();
    }
    private void AddVocabulary(object sender,RoutedEventArgs e)
    {
        var spoken=SpokenBox.Text.Trim(); var spelling=SpellingBox.Text.Trim();
        if(spoken.Length<1||spelling.Length<1)return;
        SaveEntry(new(spoken,spelling)); SpokenBox.Clear(); SpellingBox.Clear();
    }
    private void RemoveVocabulary(object sender,RoutedEventArgs e)
    {
        if(VocabularyList.SelectedItem is not Row row)return;
        settings.Vocabulary.Remove(row.Entry); Save(); UpdateVocabulary();
    }
    private void UpdateVocabulary()=>VocabularyList.ItemsSource=settings.Vocabulary.Select(e=>new Row(e,e.SpokenForm+" → "+e.Spelling)).ToArray();
    private void SettingsChanged(object sender,RoutedEventArgs e)
    {
        if(!ready)return;
        settings.Language=LanguageBox.SelectedValue as string??"es";
        settings.AutoInsert=AutoInsertBox.IsChecked==true; settings.Sound=SoundBox.IsChecked==true;
        settings.DuckAudio=DuckAudioBox.IsChecked==true;
        if(DuckPercentBox.SelectedItem is int percent) settings.DuckPercent=percent;
        DuckPercentBox.IsEnabled=settings.DuckAudio;
        settings.LearnCorrections=LearnBox.IsChecked==true;
        if(!settings.LearnCorrections) observation?.Cancel();
        Save();
    }
    private void Save() { try { settings.Save(); } catch(Exception ex) { StatusText.Text="No se pudo guardar: "+ex.Message; } }
    private void UpdateHotkeyLabel()
    {
        string mods=(settings.HotKeyModifiers&2)!=0?"Ctrl + ":"";
        if((settings.HotKeyModifiers&1)!=0)mods+="Alt + ";
        if((settings.HotKeyModifiers&4)!=0)mods+="Shift + ";
        if((settings.HotKeyModifiers&8)!=0)mods+="Win + ";
        HotkeyBox.Text=mods+KeyInterop.KeyFromVirtualKey((int)settings.HotKeyCode);
    }
    private void ChangeHotkey(object sender,RoutedEventArgs e)
    {
        if(recording||busy)return;
        capturing=true; hotkey?.Unregister(); HotkeyBox.Focus(); HotkeyBox.Text="Pulsa una nueva combinación…";
    }
    private void CancelHotkeyCapture()
    {
        if(!capturing)return;
        capturing=false;
        if(hotkey?.Register(settings.HotKeyModifiers,settings.HotKeyCode)!=true)
            StatusText.Text="El atajo anterior está ocupado. Elige una nueva combinación.";
        UpdateHotkeyLabel();
    }
    private void HotkeyLostFocus(object sender,KeyboardFocusChangedEventArgs e)=>CancelHotkeyCapture();
    private void HotkeyCapture(object sender,KeyEventArgs e)
    {
        if(!capturing)return;
        e.Handled=true;
        Key key=e.Key==Key.System?e.SystemKey:e.Key;
        if(key==Key.Escape) { CancelHotkeyCapture(); return; }
        if(key is Key.LeftAlt or Key.RightAlt or Key.LeftCtrl or Key.RightCtrl or Key.LeftShift or Key.RightShift or Key.LWin or Key.RWin) return;
        var modifier=Keyboard.Modifiers;
        uint flags=(modifier.HasFlag(ModifierKeys.Alt)?1u:0)|(modifier.HasFlag(ModifierKeys.Control)?2u:0)|(modifier.HasFlag(ModifierKeys.Shift)?4u:0)|(modifier.HasFlag(ModifierKeys.Windows)?8u:0);
        if((flags&11)==0) { HotkeyBox.Text="Usa Ctrl, Alt o Win con otra tecla."; return; }
        uint code=(uint)KeyInterop.VirtualKeyFromKey(key);
        if(code==0 || hotkey?.Register(flags,code)!=true) { HotkeyBox.Text="Atajo ocupado. Elige otro o pulsa Esc."; return; }
        settings.HotKeyModifiers=flags; settings.HotKeyCode=code; capturing=false; UpdateHotkeyLabel(); Save();
    }
}
