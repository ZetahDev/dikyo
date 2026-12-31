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
    private readonly HistoryStore history;
    private readonly System.Windows.Threading.DispatcherTimer historyTimer;
    private Guid? historyTicket;
    private HistoryWindow? historyWindow;
    private readonly OutputDucking output = new();
    private readonly LocalTextModel textModel = new();
    private string activePolishMode="off", activePolishModel="";
    private WritingStyle activeWritingStyle=WritingStyle.General;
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
    private bool ready, recording, busy, closing, capturing, recoveryOffered, recoveringVolume;
    private sealed record Choice(string Value,string Label);
    private sealed record Row(VocabularyEntry Entry,string Display);
    private sealed record AppStyleRow(string Identity,WritingStyle Style,string Display);

    public MainWindow()
    {
        InitializeComponent();
        history=new(settings.HistoryEnabled,settings.HistoryRetentionDays);
        historyTimer=new() { Interval=TimeSpan.FromMinutes(1) };
        historyTimer.Tick+=(_,_)=>history.Prune();
        historyTimer.Start();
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
        ActivationBox.SelectedIndex=settings.HoldToRecord?1:0;
        PolishModeBox.ItemsSource=new[]{new Choice("off","Sin cambios"),new Choice("light","Limpieza ligera"),new Choice("localModel","Modelo local (Ollama)")};
        PolishModeBox.DisplayMemberPath="Label"; PolishModeBox.SelectedValuePath="Value";
        PolishModeBox.SelectedValue=settings.PolishMode;
        if(PolishModeBox.SelectedIndex<0) PolishModeBox.SelectedIndex=0;
        PolishModelBox.ItemsSource=string.IsNullOrEmpty(settings.PolishModel)?Array.Empty<string>():new[]{settings.PolishModel};
        PolishModelBox.SelectedItem=settings.PolishModel;
        PolishModelsPanel.Visibility=settings.PolishMode=="localModel"?Visibility.Visible:Visibility.Collapsed;
        AppStylesBox.IsChecked=settings.AppWritingStyles;
        AppStylesPanel.Visibility=settings.AppWritingStyles?Visibility.Visible:Visibility.Collapsed;
        AppStyleBox.ItemsSource=Enum.GetValues<WritingStyle>().Select(style=>new Choice(WritingStyles.Key(style),WritingStyles.Title(style))).ToArray();
        AppStyleBox.DisplayMemberPath="Label"; AppStyleBox.SelectedValuePath="Value";
        AppStyleBox.SelectedValue="general";
        UpdateAppStyles();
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
            hotkey=new HotKey(this,ShortcutActivated,()=>settings.HoldToRecord?ShortcutBehavior.Hold:ShortcutBehavior.Toggle,
                ()=>!recording&&!busy&&!closing&&!capturing&&!recoveringVolume&&previewState==MicrophonePreviewState.Idle,()=>{if(recording) Cancel();},
                ()=>{if(recording||busy||editPreview is not null) Cancel();});
            if(!hotkey.Register(settings.HotKeyModifiers,settings.HotKeyCode)) StatusText.Text="Atajo ocupado. Cambia la combinación en Configuración.";
            if(!hotkey.RegisterEdit(settings.EditHotKeyModifiers,settings.EditHotKeyCode)) StatusText.Text="Atajo de edición ocupado. Cámbialo en Configuración.";
        };
        Deactivated+=(_,_)=>{ CancelHotkeyCapture(); _=StopMicrophonePreview("Prueba finalizada."); };
        ready=true; UpdateMicrophoneControls();
        Loaded+=async(_,_)=>{
            if(!recoveryOffered)
            {
                recoveryOffered=true;
                if(output.HasPendingRecovery)
                {
                    recoveringVolume=true;
                    var choice=MessageBox.Show(this,
                        "Dikyo detectó una reducción de volumen pendiente. Solo restaurará el mismo dispositivo si sigue en el nivel reducido. ¿Restaurar el volumen anterior? Elige No para conservar el nivel actual.",
                        "Recuperar volumen",MessageBoxButton.YesNo,MessageBoxImage.Question,MessageBoxResult.No);
                    bool recovered=output.Recover(choice==MessageBoxResult.Yes);
                    recoveringVolume=false;
                    if(!recovered)MessageBox.Show(this,"No se pudo completar la recuperación. Vuelve a abrir Dikyo para intentarlo.",
                        "Recuperar volumen",MessageBoxButton.OK,MessageBoxImage.Information);
                }
            }
            try { await Task.Run(recognizer.Warm); if(!recording&&!busy) StatusText.Text="Motor listo. Usa el atajo en cualquier campo editable."; }
            catch(Exception ex) { StatusText.Text=ex.Message; }
        };
    }

    private void OpenHistory(object sender,RoutedEventArgs e)
    {
        if(historyWindow is null)
        {
            historyWindow=new(history,settings,Save) { Owner=this };
            historyWindow.Closed+=(_,_)=>historyWindow=null;
            historyWindow.Show();
        }
        else historyWindow.Activate();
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
        historyTimer.Stop();
        historyWindow?.Close();
        Cancel();
        microphoneTimer.Stop();
        await StopMicrophonePreview("Prueba finalizada.");
        while(busy || previewState!=MicrophonePreviewState.Idle) await Task.Delay(50);
        output.Dispose(); previewAudio.Dispose(); audio.Dispose(); recognizer.Dispose(); hotkey?.Dispose(); tray.Dispose(); overlay.Close();
        Close(); Application.Current.Shutdown();
    }
    private void ShortcutActivated(ShortcutAction action,bool editMode)
    {
        switch(action)
        {
            case ShortcutAction.Toggle: ToggleMode(editMode); break;
            case ShortcutAction.Begin:
                if(!recording&&!busy&&!capturing&&!closing&&!recoveringVolume&&previewState==MicrophonePreviewState.Idle) ToggleMode(editMode);
                else hotkey?.SessionEnded();
                break;
            case ShortcutAction.End:
                if(recording) Toggle();
                break;
            case ShortcutAction.Cancel:
                if(recording) Cancel();
                break;
        }
    }
    private void Dictate_Click(object sender,RoutedEventArgs e)=>Toggle();
    private void Toggle()=>ToggleMode(false);
    private async void ToggleMode(bool editMode)
    {
        if(closing||busy||capturing||recoveringVolume) return;
        if(previewState!=MicrophonePreviewState.Idle)
        {
            MicrophoneMessage.Text="Detén la prueba antes de dictar.";
            return;
        }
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
                    StatusText.Text=message; overlay.Render(message); activeEditSelection=null; historyTicket=null; hotkey?.SessionEnded(); return;
                }
            }
            activeWritingStyle=AppWritingContext.Capture(!editMode && settings.AppWritingStyles && activePolishMode=="localModel",
                settings.AppStyleOverrides,AppWritingContext.ForegroundIdentity);

            historyTicket=!editMode && history.Enabled?history.Begin(target?.PermitsHistory()==true):null;
            try
            {
                RefreshMicrophones();
                if(microphoneDisconnected) throw new InvalidOperationException("El micrófono seleccionado no está conectado. Elige otro.");
                if(settings.DuckAudio) output.Begin(Math.Clamp(settings.DuckPercent,5,50)/100f);
                captureId=audio.Start(settings.MicrophoneDeviceId); recording=true; UpdateMicrophoneControls(); work=new CancellationTokenSource();
                bool escapeAvailable=hotkey?.SetEscapeEnabled(true)==true;
                if(settings.Sound) SystemSounds.Asterisk.Play();
                StatusText.Text="Grabando…"; DictateButton.Content="Detener";
                string listening=activeEditSelection is not null?"Indica cómo editar el texto…":"Escuchando…";
                overlay.Render(escapeAvailable?listening+" · Esc para cancelar":listening,stop:true);
                _=LimitRecordingAsync(work.Token);
            }
            catch(Exception ex)
            {
                hotkey?.SessionEnded();
                if(recording) Cancel();
                else { output.End(); hotkey?.SetEscapeEnabled(false); }
                StatusText.Text=ex.Message; overlay.Render(ex.Message);
            }
            return;
        }
        if(audio.HasInterrupted(captureId)) { CaptureInterrupted(captureId,null); return; }
        recording=false; busy=true; hotkey?.SessionEnded(); UpdateMicrophoneControls(); hotkey?.SetEscapeEnabled(false); DictateButton.Content="Dictar";
        var token=work?.Token??CancellationToken.None;
        var selection=activeEditSelection; activeEditSelection=null;
        var ticket=historyTicket; historyTicket=null;
        StatusText.Text="Transcribiendo…"; overlay.Render("Transcribiendo localmente…");
        try
        {
            float[] pcm;
            try { pcm=await audio.StopAsync(); }
            finally { output.End(); }
            if(settings.Sound) SystemSounds.Beep.Play();
            string language=settings.Language;
            var vocabulary=settings.Vocabulary.ToArray();
            string recognized=await Task.Run(()=>recognizer.Transcribe(pcm,language,VocabularyRules.Hints(vocabulary)));
            string result=VocabularyRules.Apply(vocabulary,recognized);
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
                    try { result=await textModel.PolishAsync(result,activePolishModel,token,activeWritingStyle); }
                    catch(Exception) when(!token.IsCancellationRequested) { polishFallback=true; }
                }
            }
            token.ThrowIfCancellationRequested();
            last=result;
            if(string.IsNullOrWhiteSpace(result)) { overlay.Render("No se reconoció voz."); StatusText.Text="No se reconoció voz."; return; }
            if(settings.AutoInsert && target is not null)
            {
                var outcome=await target.PasteAsync(result,settings.LearnCorrections,token);
                token.ThrowIfCancellationRequested();
                if(ticket is not null && HistoryPrivacy.PermitsTransformation(recognized,result) && outcome.Outcome!=PasteOutcome.FocusChanged && outcome.Outcome!=PasteOutcome.NoField)
                    history.Record(result,ticket,target.PermitsHistory());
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
            else {
                if(ticket is not null && HistoryPrivacy.PermitsTransformation(recognized,result)) history.Record(result,ticket,target?.PermitsHistory()==true);
                StatusText.Text=polishFallback?"Texto original listo: modelo local no disponible.":"Texto listo.";
                overlay.Render(StatusText.Text,last,copy:true); }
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
        observation?.Cancel(); pending=null; work?.Cancel(); historyTicket=null;
        if(editPreview is not null) last="";
        editPreview=null; activeEditSelection=null;
        if(recording)
        {
            recording=false; busy=true; hotkey?.SessionEnded(); hotkey?.SetEscapeEnabled(false);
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
        recording=false; busy=true; captureId=Guid.Empty; historyTicket=null; hotkey?.SessionEnded();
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
        if(SaveEntry(pending)) {pending=null; overlay.Hide();}
    }
    private bool SaveEntry(VocabularyEntry entry)
    {
        try
        {
            var rule=PortableDictionary.ValidateRule(entry.SpokenForm,entry.Spelling);
            var updated=settings.Vocabulary.Where(e=>PortableDictionary.Key(e.SpokenForm)!=PortableDictionary.Key(rule.SpokenForm)).ToList();
            if(updated.Count>=PortableDictionary.MaximumEntries) throw new InvalidDataException("El diccionario admite hasta 500 entradas.");
            updated.Add(rule);
            PersistVocabulary(updated);
            DictionaryStatus.Text="Palabra guardada.";
            return true;
        }
        catch(Exception ex) { DictionaryStatus.Text="No se guardó: "+ex.Message; return false; }
    }

    private void PersistVocabulary(System.Collections.Generic.List<VocabularyEntry> entries)
    {
        var original=settings.Vocabulary;
        settings.Vocabulary=entries;
        try { settings.Save(); }
        catch { settings.Vocabulary=original; throw; }
        UpdateVocabulary();
    }

    private void AddVocabulary(object sender,RoutedEventArgs e)
    {
        var spelling=SpellingBox.Text;
        var spoken=string.IsNullOrWhiteSpace(SpokenBox.Text)?spelling:SpokenBox.Text;
        if(SaveEntry(new(spoken,spelling))) { SpokenBox.Clear(); SpellingBox.Clear(); }
    }

    private void ImportDictionary(object sender,RoutedEventArgs e)
    {
        if(recording||busy||capturing) return;
        var picker=new Microsoft.Win32.OpenFileDialog { Title="Importar diccionario Dikyo", Filter="Diccionario JSON (*.json)|*.json", Multiselect=false };
        if(picker.ShowDialog(this)!=true || recording||busy||capturing) return;
        try
        {
            var plan=PortableDictionary.Merge(PortableDictionary.Read(picker.FileName),settings.Vocabulary);
            PersistVocabulary(plan.Entries);
            DictionaryStatus.Text=$"Importadas: {plan.Added}. Existentes conservadas: {plan.Skipped}.";
        }
        catch(Exception ex) { DictionaryStatus.Text="No se importó: "+ex.Message; }
    }

    private void ExportDictionary(object sender,RoutedEventArgs e)
    {
        if(recording||busy||capturing) return;
        var picker=new Microsoft.Win32.SaveFileDialog { Title="Exportar diccionario Dikyo", Filter="Diccionario JSON (*.json)|*.json", FileName="dikyo-dictionary.json", DefaultExt=".json", AddExtension=true, OverwritePrompt=true };
        if(picker.ShowDialog(this)!=true || recording||busy||capturing) return;
        try
        {
            PortableDictionary.Write(picker.FileName,settings.Vocabulary);
            DictionaryStatus.Text=$"Diccionario exportado ({settings.Vocabulary.Count} entradas).";
        }
        catch(Exception ex) { DictionaryStatus.Text="No se exportó: "+ex.Message; }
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
        bool hold=ActivationBox.SelectedIndex==1;
        if(settings.HoldToRecord!=hold)
        {
            hotkey?.CancelHold();
            settings.HoldToRecord=hold;
        }
        settings.Language=LanguageBox.SelectedValue as string??"es";
        settings.AutoInsert=AutoInsertBox.IsChecked==true; settings.Sound=SoundBox.IsChecked==true;
        settings.DuckAudio=DuckAudioBox.IsChecked==true;
        if(DuckPercentBox.SelectedItem is int percent) settings.DuckPercent=percent;
        DuckPercentBox.IsEnabled=settings.DuckAudio;
        settings.PolishMode=PolishModeBox.SelectedValue as string??"off";
        if(!updatingModels && PolishModelBox.SelectedItem is string model) settings.PolishModel=model;
        PolishModelsPanel.Visibility=settings.PolishMode=="localModel"?Visibility.Visible:Visibility.Collapsed;
        settings.AppWritingStyles=AppStylesBox.IsChecked==true;
        AppStylesPanel.Visibility=settings.AppWritingStyles?Visibility.Visible:Visibility.Collapsed;
        settings.LearnCorrections=LearnBox.IsChecked==true;
        if(!settings.LearnCorrections) observation?.Cancel();
        Save();
    }
    private void UpdateAppStyles()
    {
        AppStyleList.ItemsSource=settings.AppStyleOverrides.OrderBy(pair=>pair.Key,StringComparer.Ordinal)
            .Select(pair=>new AppStyleRow(pair.Key,
                WritingStyles.TryParseKey(pair.Value,out var style)?style:WritingStyle.General,
                pair.Key+" · "+WritingStyles.Title(style))).ToArray();
    }

    private void SaveAppStyle(object sender,RoutedEventArgs e)
    {
        if(AppWritingContext.NormalizeIdentifier(AppIdentityBox.Text) is not string key ||
           !WritingStyles.TryParseKey(AppStyleBox.SelectedValue as string,out var style) ||
           (!settings.AppStyleOverrides.ContainsKey(key) && settings.AppStyleOverrides.Count>=AppWritingContext.MaximumOverrides))
        {
            AppStyleFeedback.Text="Introduce un nombre de proceso válido, sin rutas (máximo 200 caracteres y 100 apps).";
            return;
        }
        settings.AppStyleOverrides[key]=WritingStyles.Key(style);
        AppIdentityBox.Clear(); AppStyleFeedback.Text="Estilo guardado."; Save(); UpdateAppStyles();
    }

    private void EditAppStyle(object sender,RoutedEventArgs e)
    {
        if(AppStyleList.SelectedItem is not AppStyleRow row) return;
        AppIdentityBox.Text=row.Identity; AppStyleBox.SelectedValue=WritingStyles.Key(row.Style);
    }

    private void RemoveAppStyle(object sender,RoutedEventArgs e)
    {
        if(AppStyleList.SelectedItem is not AppStyleRow row) return;
        settings.AppStyleOverrides.Remove(row.Identity); Save(); UpdateAppStyles();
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
