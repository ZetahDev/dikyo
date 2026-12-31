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
using Forms = System.Windows.Forms;

namespace Dikyo.Windows;

public partial class MainWindow : Window
{
    private readonly UserSettings settings = UserSettings.Load();
    private readonly AudioCapture audio = new();
    private readonly OutputDucking output = new();
    private readonly LocalTextModel textModel = new();
    private string activePolishMode="off", activePolishModel="";
    private bool updatingModels;
    private readonly TinyRecognizer recognizer = new(Path.Combine(AppContext.BaseDirectory,"Models"));
    private readonly OverlayWindow overlay = new();
    private readonly Forms.NotifyIcon tray;
    private HotKey? hotkey;
    private InsertionTarget? target;
    private InsertionTarget.Selection? activeEditSelection;
    private (InsertionTarget Target,InsertionTarget.Selection Selection,string Result)? editPreview;
    private bool capturingEdit;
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
        var devices=AudioCapture.Devices().Select(d=>new Choice(d.Id.ToString(),d.Name)).ToList();
        MicrophoneBox.ItemsSource=devices; MicrophoneBox.DisplayMemberPath="Label"; MicrophoneBox.SelectedValuePath="Value";
        MicrophoneBox.SelectedValue=settings.Microphone.ToString();
        if (MicrophoneBox.SelectedIndex<0 && devices.Count>0) MicrophoneBox.SelectedIndex=0;
        AutoInsertBox.IsChecked=settings.AutoInsert; SoundBox.IsChecked=settings.Sound; LearnBox.IsChecked=settings.LearnCorrections;
        DuckAudioBox.IsChecked=settings.DuckAudio;
        DuckPercentBox.ItemsSource=new[]{5,15,30,50};
        DuckPercentBox.SelectedItem=new[]{5,15,30,50}.Contains(settings.DuckPercent)?settings.DuckPercent:15;
        DuckPercentBox.IsEnabled=settings.DuckAudio;
        PolishModeBox.ItemsSource=new[]{new Choice("off","Sin cambios"),new Choice("light","Limpieza ligera"),new Choice("localModel","Modelo local (Ollama)")};
        PolishModeBox.DisplayMemberPath="Label"; PolishModeBox.SelectedValuePath="Value";
        PolishModeBox.SelectedValue=settings.PolishMode;
        if(PolishModeBox.SelectedIndex<0) PolishModeBox.SelectedIndex=0;
        PolishModelBox.ItemsSource=string.IsNullOrEmpty(settings.PolishModel)?Array.Empty<string>():new[]{settings.PolishModel};
        PolishModelBox.SelectedItem=settings.PolishModel;
        PolishModelsPanel.Visibility=settings.PolishMode=="localModel"?Visibility.Visible:Visibility.Collapsed;
        UpdateVocabulary(); UpdateHotkeyLabel();
        audio.UnexpectedStop+=(id,error)=>Dispatcher.BeginInvoke(new Action(()=>CaptureInterrupted(id,error)));
        overlay.StopRequested+=Toggle; overlay.CancelRequested+=Cancel; overlay.CopyRequested+=Copy; overlay.AcceptRequested+=Accept; overlay.ReplaceRequested+=ApplyEdit;
        tray=new Forms.NotifyIcon { Text="Dikyo", Icon=new System.Drawing.Icon(Application.GetResourceStream(new Uri("pack://application:,,,/Assets/Dikyo.ico")).Stream), Visible=true };
        tray.DoubleClick+=(_,_)=>Dispatcher.Invoke(ShowSettings);
        var menu=new Forms.ContextMenuStrip();
        menu.Items.Add("Dictar / detener",null,(_,_)=>Dispatcher.Invoke(Toggle));
        menu.Items.Add("Configuración",null,(_,_)=>Dispatcher.Invoke(ShowSettings));
        menu.Items.Add("Salir",null,(_,_)=>Dispatcher.Invoke(Quit));
        tray.ContextMenuStrip=menu;
        SourceInitialized+=(_,_)=>{
            hotkey=new HotKey(this,Toggle,()=>{if(recording) Cancel();},()=>ToggleMode(true));
            if(!hotkey.Register(settings.HotKeyModifiers,settings.HotKeyCode)) StatusText.Text="Atajo ocupado. Cambia la combinación en Configuración.";
            if(!hotkey.RegisterEdit(settings.EditHotKeyModifiers,settings.EditHotKeyCode)) StatusText.Text="Atajo de edición ocupado. Cámbialo en Configuración.";
        };
        Deactivated+=(_,_)=>CancelHotkeyCapture();
        ready=true;
        Loaded+=async(_,_)=>{
            try { await Task.Run(recognizer.Warm); if(!recording&&!busy) StatusText.Text="Motor listo. Usa el atajo en cualquier campo editable."; }
            catch(Exception ex) { StatusText.Text=ex.Message; }
        };
    }

    private void ShowSettings() { Show(); WindowState=WindowState.Normal; Activate(); }
    private void HideSettings(object sender,RoutedEventArgs e) { CancelHotkeyCapture(); Hide(); }
    protected override void OnClosing(CancelEventArgs e)
    {
        if(!closing) { e.Cancel=true; CancelHotkeyCapture(); Hide(); }
        base.OnClosing(e);
    }
    private async void Quit()
    {
        if(closing)return;
        closing=true;
        Cancel();
        while(busy) await Task.Delay(50);
        output.Dispose(); audio.Dispose(); recognizer.Dispose(); hotkey?.Dispose(); tray.Dispose(); overlay.Close();
        Close(); Application.Current.Shutdown();
    }
    private void Dictate_Click(object sender,RoutedEventArgs e)=>Toggle();
    private void Toggle()=>ToggleMode(false);
    private async void ToggleMode(bool editMode)
    {
        if(closing||busy||capturing) return;
        if(!recording)
        {
            observation?.Cancel(); pending=null; last=""; editPreview=null; activeEditSelection=null;
            target=InsertionTarget.Capture();
            activePolishMode=settings.PolishMode; activePolishModel=settings.PolishModel;
            if(editMode)
            {
                activeEditSelection=target?.SelectedText();
                if(activeEditSelection is null || string.IsNullOrEmpty(activePolishModel))
                {
                    string message=string.IsNullOrEmpty(activePolishModel)?"Selecciona un modelo local en Configuración.":"Selecciona texto editable antes de usar el atajo.";
                    StatusText.Text=message; overlay.Render(message); activeEditSelection=null; return;
                }
            }
            try
            {
                if(MicrophoneBox.SelectedValue is not string device || !int.TryParse(device,out int id))
                    throw new InvalidOperationException("No hay un micrófono disponible.");
                if(settings.DuckAudio) output.Begin(Math.Clamp(settings.DuckPercent,5,50)/100f);
                captureId=audio.Start(id); recording=true; work=new CancellationTokenSource();
                bool escapeAvailable=hotkey?.SetEscapeEnabled(true)==true;
                if(settings.Sound) SystemSounds.Asterisk.Play();
                StatusText.Text="Grabando…"; DictateButton.Content="Detener";
                string listening=activeEditSelection is not null?"Indica cómo editar el texto…":"Escuchando…";
                overlay.Render(escapeAvailable?listening+" · Esc para cancelar":listening,stop:true);
                _=LimitRecordingAsync(work.Token);
            }
            catch(Exception ex) { output.End(); hotkey?.SetEscapeEnabled(false); StatusText.Text=ex.Message; overlay.Render(ex.Message); }
            return;
        }
        if(audio.HasInterrupted(captureId)) { CaptureInterrupted(captureId,null); return; }
        recording=false; busy=true; hotkey?.SetEscapeEnabled(false); DictateButton.Content="Dictar";
        var token=work?.Token??CancellationToken.None;
        var selection=activeEditSelection; activeEditSelection=null;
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
            if(selection is not null && target is not null)
            {
                StatusText.Text="Editando con el modelo local…"; overlay.Render(StatusText.Text);
                try
                {
                    string updated=await textModel.TransformAsync(VoiceEdit.Payload(selection.Text,result),VoiceEdit.Instruction,activePolishModel,token,preserveWhitespace:true);
                    token.ThrowIfCancellationRequested();
                    if(updated==selection.Text) { StatusText.Text="El modelo no propuso cambios."; overlay.Render(StatusText.Text); return; }
                    last=updated; editPreview=(target,selection,updated);
                    StatusText.Text="Revisa el resultado antes de reemplazar.";
                    overlay.Render(StatusText.Text,updated,copy:true,replace:true);
                }
                catch(Exception) when(!token.IsCancellationRequested)
                { StatusText.Text="No se pudo editar con el modelo local. La selección sigue intacta."; overlay.Render(StatusText.Text); }
                return;
            }
            bool polishFallback=false;
            if(!string.IsNullOrWhiteSpace(result))
            {
                if(activePolishMode=="light") result=LightPolish.Apply(result);
                else if(activePolishMode=="localModel")
                {
                    StatusText.Text="Puliendo localmente…"; overlay.Render("Puliendo localmente…");
                    try { result=await textModel.PolishAsync(result,activePolishModel,token); }
                    catch(Exception) when(!token.IsCancellationRequested) { polishFallback=true; }
                }
            }
            token.ThrowIfCancellationRequested();
            last=result;
            if(string.IsNullOrWhiteSpace(result)) { overlay.Render("No se reconoció voz."); StatusText.Text="No se reconoció voz."; return; }
            if(settings.AutoInsert && target is not null)
            {
                var outcome=await target.PasteAsync(result,settings.LearnCorrections,token);
                if(outcome.Outcome==PasteOutcome.Inserted)
                {
                    StatusText.Text=polishFallback?"Texto original insertado: modelo local no disponible.":"Texto insertado.";
                    if(polishFallback) overlay.Render(StatusText.Text); else overlay.Hide();
                    if(outcome.Scope is not null) _=ObserveAsync(target,outcome.Scope,settings.ObservationSeconds);
                    return;
                }
                var message=outcome.Outcome==PasteOutcome.Unverified
                    ?"No se pudo verificar la inserción. Comprueba el campo antes de copiar."
                    :"No se insertó automáticamente. Puedes copiar el texto.";
                if(polishFallback) message+=" Se conservó el original.";
                StatusText.Text=message; overlay.Render(message,last,copy:true);
            }
            else { StatusText.Text=polishFallback?"Texto original listo: modelo local no disponible.":"Texto listo."; overlay.Render(StatusText.Text,last,copy:true); }
        }
        catch(OperationCanceledException) { overlay.Hide(); StatusText.Text="Cancelado."; }
        catch(Exception ex) { StatusText.Text=ex.Message; overlay.Render(ex.Message,last.Length==0?null:last,copy:last.Length>0); }
        finally { busy=false; work?.Cancel(); work?.Dispose(); work=null; }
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
        if(editPreview is not null) last="";
        editPreview=null; activeEditSelection=null;
        if(recording)
        {
            recording=false; busy=true; hotkey?.SetEscapeEnabled(false);
            try { await audio.StopAsync(); } catch(Exception) { }
            finally { output.End(); busy=false; work?.Dispose(); work=null; }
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
        target=null; last=""; activeEditSelection=null;
        DictateButton.Content="Dictar";
        var message="El micrófono se desconectó o dejó de responder. Intenta dictar de nuevo.";
        if(error is not null) message+=" "+error.Message;
        StatusText.Text=message;
        overlay.Render(message);
        try { await audio.StopAsync(); } catch(Exception) { }
        finally { busy=false; work?.Dispose(); work=null; }
    }

    private async void ApplyEdit()
    {
        if(recording||busy||editPreview is not { } edit) return;
        editPreview=null;
        if(!edit.Target.MatchesSelection(edit.Selection))
        {
            StatusText.Text="La selección cambió. Puedes copiar el resultado.";
            overlay.Render(StatusText.Text,last,copy:true);
            return;
        }
        busy=true; work=new CancellationTokenSource();
        var token=work.Token;
        overlay.Render("Reemplazando selección…");
        try
        {
            var outcome=await edit.Target.PasteAsync(edit.Result,false,token,edit.Selection);
            if(outcome.Outcome==PasteOutcome.Inserted) { StatusText.Text="Selección reemplazada."; overlay.Hide(); }
            else { StatusText.Text="No se pudo confirmar el reemplazo. Revisa el campo o copia el resultado."; overlay.Render(StatusText.Text,last,copy:true); }
        }
        catch(OperationCanceledException) { overlay.Hide(); StatusText.Text="Cancelado."; }
        catch(Exception) { StatusText.Text="No se pudo completar la edición."; overlay.Render(StatusText.Text,last,copy:true); }
        finally { busy=false; work?.Dispose(); work=null; }
    }

    private void Copy()
    {
        if(last.Length==0)return;
        try { Clipboard.SetText(last); editPreview=null; overlay.Render("Copiado.",last,copy:true); }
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
        if(MicrophoneBox.SelectedValue is string mic && int.TryParse(mic,out int id)) settings.Microphone=id;
        settings.AutoInsert=AutoInsertBox.IsChecked==true; settings.Sound=SoundBox.IsChecked==true;
        settings.DuckAudio=DuckAudioBox.IsChecked==true;
        if(DuckPercentBox.SelectedItem is int percent) settings.DuckPercent=percent;
        DuckPercentBox.IsEnabled=settings.DuckAudio;
        settings.PolishMode=PolishModeBox.SelectedValue as string??"off";
        if(!updatingModels && PolishModelBox.SelectedItem is string model) settings.PolishModel=model;
        PolishModelsPanel.Visibility=settings.PolishMode=="localModel"?Visibility.Visible:Visibility.Collapsed;
        settings.LearnCorrections=LearnBox.IsChecked==true;
        if(!settings.LearnCorrections) observation?.Cancel();
        Save();
    }
    private async void FindPolishModels(object sender,RoutedEventArgs e)
    {
        if(recording||busy) return;
        FindPolishModelsButton.IsEnabled=false;
        try
        {
            var models=await textModel.AvailableModelsAsync();
            updatingModels=true;
            PolishModelBox.ItemsSource=models;
            if(models.Contains(settings.PolishModel)) PolishModelBox.SelectedItem=settings.PolishModel;
            else { settings.PolishModel=""; PolishModelBox.SelectedIndex=-1; Save(); }
            PolishFeedback.Text=models.Length>0?"Ollama sin nube: conexión válida.":"No hay modelos descargados.";
        }
        catch(Exception) { PolishFeedback.Text="No se pudo comprobar Ollama sin nube. Revisa la configuración."; }
        finally { updatingModels=false; FindPolishModelsButton.IsEnabled=true; }
    }
    private void Save() { try { settings.Save(); } catch(Exception ex) { StatusText.Text="No se pudo guardar: "+ex.Message; } }
    private static string HotkeyLabel(uint modifiers,uint code)
    {
        string mods=(modifiers&2)!=0?"Ctrl + ":"";
        if((modifiers&1)!=0)mods+="Alt + ";
        if((modifiers&4)!=0)mods+="Shift + ";
        if((modifiers&8)!=0)mods+="Win + ";
        return mods+KeyInterop.KeyFromVirtualKey((int)code);
    }
    private void UpdateHotkeyLabel()
    {
        HotkeyBox.Text=HotkeyLabel(settings.HotKeyModifiers,settings.HotKeyCode);
        EditHotkeyBox.Text=HotkeyLabel(settings.EditHotKeyModifiers,settings.EditHotKeyCode);
    }
    private void ChangeHotkey(object sender,RoutedEventArgs e)=>BeginHotkeyCapture(false);
    private void ChangeEditHotkey(object sender,RoutedEventArgs e)=>BeginHotkeyCapture(true);
    private void BeginHotkeyCapture(bool edit)
    {
        if(recording||busy)return;
        CancelHotkeyCapture();
        var box=edit?EditHotkeyBox:HotkeyBox;
        box.Focus();
        capturing=true; capturingEdit=edit;
        if(edit) hotkey?.UnregisterEdit(); else hotkey?.Unregister();
        box.Text="Pulsa una nueva combinación…";
    }
    private void CancelHotkeyCapture()
    {
        if(!capturing)return;
        capturing=false;
        bool restored=capturingEdit
            ? hotkey?.RegisterEdit(settings.EditHotKeyModifiers,settings.EditHotKeyCode)==true
            : hotkey?.Register(settings.HotKeyModifiers,settings.HotKeyCode)==true;
        if(!restored) StatusText.Text="El atajo anterior está ocupado. Elige una nueva combinación.";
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
        var box=capturingEdit?EditHotkeyBox:HotkeyBox;
        if((flags&11)==0) { box.Text="Usa Ctrl, Alt o Win con otra tecla."; return; }
        uint code=(uint)KeyInterop.VirtualKeyFromKey(key);
        bool success=code!=0&&(capturingEdit?hotkey?.RegisterEdit(flags,code)==true:hotkey?.Register(flags,code)==true);
        if(!success) { box.Text="Atajo ocupado. Elige otro o pulsa Esc."; return; }
        if(capturingEdit) { settings.EditHotKeyModifiers=flags; settings.EditHotKeyCode=code; }
        else { settings.HotKeyModifiers=flags; settings.HotKeyCode=code; }
        capturing=false; UpdateHotkeyLabel(); Save();
    }
}
