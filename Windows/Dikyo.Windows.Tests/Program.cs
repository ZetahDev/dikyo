using System.IO;
using System.Diagnostics;
using System.Net.Http;
using System.Text.Json;

using Dikyo.Windows;
using NAudio.Wave;
static void Require(bool result,string name)
{
    if(!result)throw new InvalidOperationException("FAIL: "+name);
    Console.WriteLine("PASS: "+name);
}
Require(TinyRecognizer.Render([new("Hola",false),new("mundo",false),new(".",true)])=="Hola mundo.","word rendering");
VocabularyEntry[] entries=[new("Tini A SR","TinyASR"),new("tiples","Typeless")];
Require(VocabularyRules.Apply(entries,"Tini A SR y tiples.")=="TinyASR y Typeless.","dictionary correction");
Require(VocabularyRules.Apply(entries,"xTini A SRz")=="xTini A SRz","whole phrase only");
Require(VocabularyRules.SuggestCorrection("Hola Tini ASR","Hola TinyASR")?.Spelling=="TinyASR","suggest correction");
Require(VocabularyRules.SuggestCorrection("Hola mundo","El clima está lluvioso") is null,"reject unrelated changes");
Require(VocabularyRules.Hints(entries).Contains("TinyASR"),"model context");
Require(InsertionTarget.Confirm("antes","antes hola","hola"),"verify actual insertion");
Require(!InsertionTarget.Confirm("hola","hola","hola"),"do not assume unchanged field success");
var scope=CorrectionScope.Make("Antes hola después","hola");
Require(scope?.Extract("Antes hello después")=="hello","capture only inserted fragment");
Require(scope?.Extract("Changed hello después") is null,"do not track unrelated text");
using var model=new TinyRecognizer(Path.Combine(AppContext.BaseDirectory,"Models"));
model.Warm();
Require(model.Transcribe(new float[16000*2],"es")=="","silence");
foreach(var (filename,language,expected) in new[]{("spanish.wav","es","hola"),("english.wav","en","hello")})
{
    using var wav=new WaveFileReader(Path.Combine(AppContext.BaseDirectory,"Fixtures",filename));
    Require(wav.WaveFormat.SampleRate==16000&&wav.WaveFormat.Channels==1,"fixture format: "+language);
    var provider=wav.ToSampleProvider();
    float[] buffer=new float[checked((int)wav.SampleCount)];
    int count=provider.Read(buffer,0,buffer.Length);
    string result=model.Transcribe(buffer[..count],language);
    Console.WriteLine("Transcript ("+language+"): "+result);
    Require(result.Contains(expected,StringComparison.OrdinalIgnoreCase),"real native recognition: "+language);
}

var fakeOutput=new FakeOutput(0.8f);
using(var duck=new OutputDucking(()=>fakeOutput,_=>fakeOutput,new FakeJournal()))
{
    duck.Begin(0.15f);
    Require(Math.Abs(fakeOutput.Volume-0.12f)<0.0001f,"reduce output relative to previous volume");
    duck.Begin(0.15f);
    Require(Math.Abs(fakeOutput.Volume-0.12f)<0.0001f,"avoid nested reduction");
    duck.End();
    Require(Math.Abs(fakeOutput.Volume-0.8f)<0.0001f,"restore previous output volume");
}
var manual=new FakeOutput(0.6f);
using(var duck=new OutputDucking(()=>manual,_=>manual,new FakeJournal()))
{
    duck.Begin(0.15f);
    manual.Volume=0.42f;
    duck.End();
    Require(Math.Abs(manual.Volume-0.42f)<0.0001f,"respect manual volume change");
}
using(var duck=new OutputDucking(()=>throw new InvalidOperationException("no output"),_=>throw new InvalidOperationException(),new FakeJournal()))
{
    duck.Begin(0.15f);
    duck.End();
    Require(true,"unsupported output does not prevent dictation");
}

var recoveryOutput=new FakeOutput(0.8f);
var journal=new FakeJournal();
using(var running=new OutputDucking(()=>recoveryOutput,_=>recoveryOutput,journal))
{
    recoveryOutput.BeforeWrite=()=>Require(journal.Record is not null,"write-ahead record persisted before output change");
    running.Begin(0.15f);
    recoveryOutput.BeforeWrite=null;
    var afterCrash=new FakeJournal { Record=journal.Record };
    using var reopened=new OutputDucking(()=>recoveryOutput,_=>recoveryOutput,afterCrash);
    Require(reopened.HasPendingRecovery,"restart detects pending volume recovery");
    reopened.Begin(0.15f);
    Require(Math.Abs(recoveryOutput.Volume-0.12f)<0.0001f,"no automatic restoration or nesting before user choice");
    Require(reopened.Recover(true)&&Math.Abs(recoveryOutput.Volume-0.8f)<0.0001f&&afterCrash.Record is null,"explicit restart restoration clears record");
}
var pendingRecord=new OutputDucking.Recovery("test",0.8f,0.12f);
var keep=new FakeOutput(0.12f);
using(var reopened=new OutputDucking(()=>keep,_=>keep,new FakeJournal { Record=pendingRecord }))
    Require(reopened.Recover(false)&&Math.Abs(keep.Volume-0.12f)<0.0001f,"keep choice does not restore volume");
var changed=new FakeOutput(0.42f);
using(var reopened=new OutputDucking(()=>changed,_=>changed,new FakeJournal { Record=pendingRecord }))
    Require(reopened.Recover(true)&&Math.Abs(changed.Volume-0.42f)<0.0001f,"restart respects manual level");
var wrong=new FakeOutput(0.12f) { Id="other" };
using(var reopened=new OutputDucking(()=>wrong,_=>wrong,new FakeJournal { Record=pendingRecord }))
    Require(!reopened.Recover(true)&&reopened.HasPendingRecovery&&Math.Abs(wrong.Volume-0.12f)<0.0001f,"different endpoint remains untouched");
var failure=new FakeOutput(0.8f);
var failedJournal=new FakeJournal { FailNext=true };
using(var failing=new OutputDucking(()=>failure,_=>failure,failedJournal))
{
    failing.Begin(0.15f);
    Require(Math.Abs(failure.Volume-0.8f)<0.0001f&&failedJournal.Record is null,"failed journal save prevents audio modification");
    failing.Begin(0.15f);
    failure.FailRestore=true;
    failing.End();
    Require(failing.HasPendingRecovery&&!failing.Recover(true),"failed restoration retains record");
    failure.FailRestore=false;
    Require(failing.Recover(true)&&Math.Abs(failure.Volume-0.8f)<0.0001f,"failed restore can be retried safely");
}

string recoveryDirectory=Path.Combine(Path.GetTempPath(),Guid.NewGuid().ToString());
try
{
    using(var file=new OutputDucking.FileVolumeJournal(recoveryDirectory))
    {
        file.Save(pendingRecord);
        using var locked=new OutputDucking.FileVolumeJournal(recoveryDirectory);
        bool blocked=false;
        try { locked.Save(null); } catch(IOException) { blocked=true; }
        Require(blocked&&file.Load()==pendingRecord,"file journal prevents concurrent owner overwrite");
    }
    using var reopened=new OutputDucking.FileVolumeJournal(recoveryDirectory);
    Require(reopened.Load()==pendingRecord,"file journal survives process reopening");
    var rounded=pendingRecord with { Lowered=0.1f };
    reopened.Save(rounded);
    Require(reopened.Load()==rounded,"atomic file replacement retains complete recovery record");
    reopened.Save(null);
    Require(reopened.Load() is null,"normal cleanup removes recovery record");
}
finally { Directory.Delete(recoveryDirectory,true); }

var roundedOutput=new FakeOutput(0.8f) { RoundDown=true, FailRestore=true };
var roundedJournal=new FakeJournal { FailOnSave=2 };
using(var roundedDucking=new OutputDucking(()=>roundedOutput,_=>roundedOutput,roundedJournal))
{
    roundedDucking.Begin(0.15f);
    Require(Math.Abs(roundedOutput.Volume-0.1f)<0.0001f&&roundedJournal.Record?.Lowered==0.1f,"rounded level retained when journal update and restoration transiently fail");
    roundedOutput.FailRestore=false;
    roundedDucking.End();
    Require(Math.Abs(roundedOutput.Volume-0.8f)<0.0001f&&roundedJournal.Record is null,"rounded level can be restored at normal stop");
}

var unexpected=new CaptureCompletion();
var captureFailure=new InvalidOperationException("microphone disconnected");
Require(unexpected.Complete(captureFailure),"unexpected capture stop is reported");
Require(ReferenceEquals(await unexpected.Task,captureFailure),"capture error is retained");
Require(!unexpected.Complete(captureFailure),"duplicate capture stop does not notify");
var requested=new CaptureCompletion();
requested.RequestStop();
Require(!requested.Complete(null) && requested.Task.IsCompletedSuccessfully,"normal stop completes without interruption");
Require(requested.Id!=unexpected.Id,"recording identity isolates stale callbacks");
var watching=new CaptureCompletion();
long now=Stopwatch.GetTimestamp();
watching.ReceivedFrames(now);
Require(!watching.MissingFrames(now+2*Stopwatch.Frequency),"normal PCM cadence");
Require(watching.MissingFrames(now+3*Stopwatch.Frequency),"missing PCM watchdog");
watching.ReceivedFrames(now+3*Stopwatch.Frequency);
Require(!watching.MissingFrames(now+4*Stopwatch.Frequency),"silent PCM buffers renew watchdog");

var gesture=new ShortcutGesture();
Require(!new UserSettings().HoldToRecord,"existing installations default to toggle");
Require(gesture.Press(ShortcutBehavior.Toggle,true,true)==ShortcutAction.Toggle,"toggle starts on press");
Require(gesture.Press(ShortcutBehavior.Toggle,false,true)==ShortcutAction.None,"repeat cannot toggle");
Require(gesture.Release(false)==ShortcutAction.None,"toggle ignores release");
Require(gesture.Press(ShortcutBehavior.Toggle,false,true)==ShortcutAction.Toggle,"toggle stops on next press");
gesture.Release(false);
Require(gesture.Press(ShortcutBehavior.Hold,true,true)==ShortcutAction.Begin,"hold begins when primary key down");
Require(gesture.Release(true)==ShortcutAction.None,"modifier release alone leaves hold active");
Require(gesture.Press(ShortcutBehavior.Hold,false,true)==ShortcutAction.None,"hold ignores repeat");
Require(gesture.Release(false)==ShortcutAction.End,"hold ends once on primary release");
Require(gesture.Release(false)==ShortcutAction.None,"duplicate release ignored");
Require(gesture.Press(ShortcutBehavior.Hold,false,true)==ShortcutAction.None,"hold cannot begin while busy");
Require(gesture.Release(false)==ShortcutAction.None,"busy press has no release action");
Require(gesture.Press(ShortcutBehavior.Hold,true,false)==ShortcutAction.None,"already released hotkey cannot begin");
Require(gesture.Release(false)==ShortcutAction.None,"quick tap has no late release action");
Require(gesture.Press(ShortcutBehavior.Hold,true,true)==ShortcutAction.Begin,"hold can begin again");
gesture.SessionEnded();
Require(gesture.Press(ShortcutBehavior.Hold,true,true)==ShortcutAction.None,"Esc or timeout suppresses held repeat");
Require(gesture.Release(false)==ShortcutAction.None,"cancelled recording ignores late key-up");
Require(gesture.Press(ShortcutBehavior.Hold,true,true)==ShortcutAction.Begin,"release re-arms hold");
Require(gesture.CancelHold()==ShortcutAction.Cancel,"behavior change or suspend cancels active hold");
Require(gesture.Press(ShortcutBehavior.Toggle,true,true)==ShortcutAction.None,"mode change cannot restart held key");
Require(gesture.Reset()==ShortcutAction.None,"reset does not cancel twice");
gesture.SuppressPress();
Require(gesture.Press(ShortcutBehavior.Hold,true,true)==ShortcutAction.None,"rebinding while pressed cannot start capture");
Require(gesture.Release(false)==ShortcutAction.None,"rebind release is ignored");
Require(gesture.Press(ShortcutBehavior.Hold,true,true)==ShortcutAction.Begin,"rebind allows next physical press");
Require(gesture.Reset()==ShortcutAction.Cancel,"reset cancels owned hold");
Require(gesture.Release(false)==ShortcutAction.None,"reset ignores late release");

Require(MicrophoneMeter.Level(0,100)==0,"meter silence");
Require(Math.Abs(MicrophoneMeter.Level(1,100)-2.0/3)<0.00001,"meter calibrated RMS");
Require(MicrophoneMeter.Level(100,100)==1 && MicrophoneMeter.Level(10000,100)==1,"meter clipping bounded");
Require(MicrophoneMeter.Level(double.NaN,100)==0 && MicrophoneMeter.Level(1,0)==0,"meter invalid input");
Require(MicrophoneDevices.Resolve("",[])==-1,"system default uses mapper");
var movedMic=new MicrophoneDevice("usb-a","USB Mic",12);
var otherMic=new MicrophoneDevice("usb-b","USB Mic",8);
Require(MicrophoneDevices.Resolve("usb-a",[otherMic,movedMic])==12,"stable endpoint selection after reordering");
bool missingRejected=false;
try { MicrophoneDevices.Resolve("usb-a",[otherMic]); }
catch(InvalidOperationException) { missingRejected=true; }
Require(missingRejected,"missing explicit microphone does not silently fall back");
Require(MicrophonePreviewPolicy.MayStart(MicrophonePreviewState.Idle,true),"preview starts when idle");
Require(!MicrophonePreviewPolicy.MayStart(MicrophonePreviewState.Idle,false),"no preview during dictation");
Require(!MicrophonePreviewPolicy.MayStart(MicrophonePreviewState.Listening,true) &&
        !MicrophonePreviewPolicy.MayStart(MicrophonePreviewState.Stopping,true),"no overlapping previews");
Require(!MicrophonePreviewPolicy.Expired(TimeSpan.FromSeconds(29.9)) &&
        MicrophonePreviewPolicy.Expired(TimeSpan.FromSeconds(30)),"preview timeout bounded");

Require(!HistoryPrivacy.PermitsTransformation("Mi contraseña es una palabra","Una palabra"),"polishing cannot remove history privacy exclusion");
Require(!HistoryPrivacy.PermitsTransformation("Una palabra","Mi contraseña es una palabra"),"polishing output privacy checked");
Require(HistoryPrivacy.PermitsTransformation("eh, hola","Hola"),"ordinary transformation may be recorded");
Require(LightPolish.Apply("Eh, mmm, TinyASR usa 16 kHz.")=="TinyASR usa 16 kHz.","local light cleanup");
Require(LightPolish.Apply("Dijo «eh»")== "Dijo «eh»","preserve quoted words");
Require(!LocalTextModel.AcceptablePolish("30 pesos","300 pesos"),"reject changed numbers");
Require(!LocalTextModel.AcceptablePolish("Saldo -30","Saldo 30"),"reject dropped minus");
Require(!LocalTextModel.AcceptablePolish("Saldo +30","Saldo -30"),"reject changed sign");
Require(!LocalTextModel.AcceptablePolish("Saldo − 30","Saldo 30"),"reject dropped Unicode minus");
Require(LocalTextModel.AcceptablePolish("Saldo -30","El saldo es -30"),"signed number remains intact");
var paths=new List<string>();
var cloudModel=new LocalTextModel((request,token)=>{
    paths.Add(request.RequestUri!.AbsolutePath);
    return Task.FromResult((200,"{\"cloud\":{\"disabled\":false}}"));
});
try { await cloudModel.PolishAsync("Texto privado","test:latest"); throw new InvalidOperationException("cloud accepted"); }
catch(InvalidOperationException) { Require(paths.SequenceEqual(new[]{"/api/status"}),"fail closed when cloud enabled"); }
var localModel=new LocalTextModel(async (request,token)=>{
    Require(request.RequestUri!.Host=="127.0.0.1","model connection is loopback");
    switch(request.RequestUri.AbsolutePath)
    {
        case "/api/status": return (200,"{\"cloud\":{\"disabled\":true}}");
        case "/api/tags": return (200,"{\"models\":[{\"name\":\"test:latest\",\"size\":123},{\"name\":\"bad:cloud\",\"size\":100},{\"name\":\"remote:latest\",\"size\":20,\"remote_host\":\"https://example.com\"}]}");
        case "/api/chat":
            using(var content=JsonDocument.Parse(await request.Content!.ReadAsStringAsync(token)))
            {
                var messages=content.RootElement.GetProperty("messages");
                Require(messages[0].GetProperty("role").GetString()=="system","instruction separate from source");
                Require(messages[1].GetProperty("content").GetString()=="Eh, tengo 30 pesos","source preserved");
            }
            return (200,"{\"message\":{\"role\":\"assistant\",\"content\":\"Tengo 30 pesos.\"},\"done\":true,\"done_reason\":\"stop\"}");
        default: throw new InvalidOperationException("unexpected URL");
    }
});
Require((await localModel.AvailableModelsAsync()).SequenceEqual(new[]{"test:latest"}),"filter remote models");
Require(await localModel.PolishAsync("Eh, tengo 30 pesos","test:latest")=="Tengo 30 pesos.","local polishing response");

using(var voice=JsonDocument.Parse(VoiceEdit.Payload("Seleccionado: \"hola\"","Resume")))
{
    Require(voice.RootElement.GetProperty("selected_text").GetString()=="Seleccionado: \"hola\"","voice edit source isolated");
    Require(voice.RootElement.GetProperty("spoken_instruction").GetString()=="Resume","voice instruction isolated");
}
bool invalidSelection=false;
try { _=VoiceEdit.Payload(new string('x',12001),"resume"); } catch(InvalidOperationException) { invalidSelection=true; }
Require(invalidSelection,"voice edit rejects oversized selection");
bool invalidDirective=false;
try { _=VoiceEdit.Payload("hola"," "); } catch(InvalidOperationException) { invalidDirective=true; }
Require(invalidDirective,"voice edit rejects empty directive");
Require(System.Text.Encoding.UTF8.GetByteCount(VoiceEdit.Payload(new string('汉',4000),"resume"))<=24000,"voice edit CJK encoding budget");
string? replacement=InsertionTarget.Replacing("hello world! hello",0,"hello world","hello");
Require(replacement=="hello! hello" && InsertionTarget.ConfirmsReplacement(replacement!,"hello! hello"),"verify shortened replacement even when occurrence count unchanged");
Require(!InsertionTarget.ConfirmsReplacement(replacement!,"hello world! hello"),"reject unchanged field");
Require(InsertionTarget.Replacing("hello world! hello",0,"wrong","hi") is null,"reject mismatched selection");
var boundaryModel=new LocalTextModel((request,token)=>Task.FromResult((200,request.RequestUri!.AbsolutePath switch {
    "/api/status"=>"{\"cloud\":{\"disabled\":true}}",
    "/api/tags"=>"{\"models\":[{\"name\":\"test\",\"size\":1}]}",
    "/api/chat"=>"{\"message\":{\"role\":\"assistant\",\"content\":\"Hola mundo\\n\"},\"done\":true}",
    _=>throw new InvalidOperationException()
})));
Require(await boundaryModel.TransformAsync("Hola mundo\n",VoiceEdit.Instruction,"test",preserveWhitespace:true)=="Hola mundo\n","voice edit preserves boundary newline");
Require(await boundaryModel.TransformAsync("Hola mundo\n","polish","test")=="Hola mundo","polishing still trims");

Require(AppWritingContext.StyleFor("WhatsApp.EXE",null)==WritingStyle.PersonalChat,"personal chat app category");
Require(AppWritingContext.StyleFor("ms-teams",null)==WritingStyle.WorkChat,"work chat app category");
Require(AppWritingContext.StyleFor("Outlook",null)==WritingStyle.Email,"email app category");
Require(AppWritingContext.StyleFor("Code - Insiders",null)==WritingStyle.Developer,"developer app category");
Require(AppWritingContext.StyleFor("chrome",null)==WritingStyle.General,"browser defaults to general");
Require(AppWritingContext.StyleFor(null,null)==WritingStyle.General,"missing process defaults to general");
var styleOverrides=AppWritingContext.ValidateOverrides(new Dictionary<string,string> {
    [" OUTLOOK.EXE "]="general", ["private-app"]="email", ["C:\\secret\\app.exe"]="workChat", ["unknown"]="invalid"
});
Require(styleOverrides.Count==2 && AppWritingContext.StyleFor("outlook",styleOverrides)==WritingStyle.General,
    "normalized overrides can disable builtin style");
Require(AppWritingContext.StyleFor("Private-App.EXE",styleOverrides)==WritingStyle.Email,"unknown app can use explicit override");
bool contextRead=false;
Require(AppWritingContext.Capture(false,styleOverrides,()=>{contextRead=true; return "private-app";})==WritingStyle.General && !contextRead,
    "context disabled does not read identity");
var privateStyle=AppWritingContext.Capture(true,styleOverrides,()=> "private-app");
var contextModel=new LocalTextModel(async (request,token)=>{
    switch(request.RequestUri!.AbsolutePath)
    {
        case "/api/status": return (200,"{\"cloud\":{\"disabled\":true}}");
        case "/api/tags": return (200,"{\"models\":[{\"name\":\"test:latest\",\"size\":123}]}");
        case "/api/chat":
            string body=await request.Content!.ReadAsStringAsync(token);
            Require(!body.Contains("private-app"),"app identifier is never sent");
            using(var content=JsonDocument.Parse(body))
            {
                var messages=content.RootElement.GetProperty("messages");
                Require(messages[0].GetProperty("content").GetString()==LocalTextModel.PolishInstruction+"\n"+WritingStyles.Instruction(WritingStyle.Email),"only fixed instruction appended");
                Require(messages[1].GetProperty("content").GetString()=="Tengo 30 pesos.","transcription remains separate");
            }
            return (200,"{\"message\":{\"role\":\"assistant\",\"content\":\"Tengo 300 pesos.\"},\"done\":true,\"done_reason\":\"stop\"}");
        default: throw new InvalidOperationException("unexpected URL");
    }
});
bool changedNumbersRejected=false;
try { await contextModel.PolishAsync("Tengo 30 pesos.","test:latest",style:privateStyle); }
catch(InvalidOperationException ex) when(ex.Message=="El resultado modificó datos o cambió demasiado.") { changedNumbersRejected=true; }
Require(changedNumbersRejected,"style cannot bypass numeric guard");

var historyFolder=Path.Combine(Path.GetTempPath(),"dikyo-history-test-"+Guid.NewGuid());
var historyFile=Path.Combine(historyFolder,"history.json");
try
{
    var timestamp=DateTimeOffset.UtcNow;
    var history=new HistoryStore(false,7,historyFile,()=>timestamp);
    Require(history.Begin(true) is null && !File.Exists(historyFile),"history off by default");
    history.SetEnabled(true);
    history.SetRetention(1);
    var ticket=history.Begin(true);
    Require(history.Begin(false) is null,"unknown/secure editor rejected");
    history.Record("Mi contraseña es secreta",ticket,true);
    history.Record("No guardar",ticket,false);
    history.Record("",ticket,true);
    history.Record("Código OTP 123456",ticket,true);
    history.Record("123456",ticket,true);
    history.Record(new string('a',16385),ticket,true);
    Require(history.Entries.Count==0,"private, blank and oversized dictation omitted");
    history.Record("Abrir reunión",ticket,true);
    timestamp=timestamp.AddHours(12);
    history.Record("Cerrar REUNIÓN",ticket,true);
    Require(history.Search("reunión").Count==2,"case-insensitive history search");
    Require(new HistoryStore(true,1,historyFile,()=>timestamp).Entries.Count==2,"history persists locally");
    timestamp=timestamp.AddHours(12).AddSeconds(1);
    history.Prune();
    Require(history.Entries.Count==1 && history.Entries[0].Text=="Cerrar REUNIÓN","expired dictation removed");
    history.Remove(history.Entries[0].Id);
    Require(!File.Exists(historyFile),"delete last entry removes file");
    for(int i=0;i<205;i++) history.Record("dictado",ticket,true);
    Require(history.Entries.Count==200,"bounded history count");
    history.Clear();
    for(int i=0;i<100;i++) history.Record(new string('a',12000),ticket,true);
    Require(history.Entries.Count<100 && new FileInfo(historyFile).Length<=HistoryStore.MaxBytes,"bounded history bytes");
    history.SetEnabled(false);
    Require(history.Entries.Count==0 && !File.Exists(historyFile),"disabling deletes history");
    history.SetEnabled(true);
    history.Record("Consentimiento anterior",ticket,true);
    Require(history.Entries.Count==0,"stale permission cannot record");
    Directory.CreateDirectory(historyFolder);
    File.WriteAllText(historyFile,"invalid-json");
    var reloaded=new HistoryStore(true,1,historyFile,()=>timestamp);
    Require(reloaded.Entries.Count==0 && !File.Exists(historyFile),"bad history removed");
}
finally { if(Directory.Exists(historyFolder)) Directory.Delete(historyFolder,true); }

// Shared fixtures exercise the same public file format as the macOS tests.
byte[] DictionaryFixture(string name) => File.ReadAllBytes(Path.Combine(AppContext.BaseDirectory,"Fixtures",name));
bool RejectsDictionary(Action action)
{
    try { action(); return false; }
    catch (InvalidDataException) { return true; }
}
var portable=PortableDictionary.Decode(DictionaryFixture("dictionary-v1.json"));
Require(portable.Count==7 && portable[0].Spelling=="TinyASR" && portable[2].Spelling=="C++" && portable[4].Spelling=="Hola ☀️" && portable[5].Spelling=="𝐀𝐈" && portable[6].SpokenForm=="𝐀𝐈","shared dictionary fixture");
Require(VocabularyRules.Apply(portable,"bold AI y 𝐀𝐈 y X𝐀𝐈X y 𝐁𝐀𝐈")=="𝐀𝐈 y AI y X𝐀𝐈X y 𝐁𝐀𝐈","supplementary Unicode dictionary rules and boundaries");
var existingRule=new VocabularyEntry("TINI A SR","Mi palabra");
var merged=PortableDictionary.Merge(portable,new[]{existingRule});
Require(merged.Added==6 && merged.Skipped==1 && merged.Entries[0]==existingRule,"preserve existing dictionary rules");
byte[] portableBytes=PortableDictionary.Encode(merged.Entries);
Require(PortableDictionary.Decode(portableBytes).SequenceEqual(merged.Entries),"portable dictionary round trip");
using(var doc=System.Text.Json.JsonDocument.Parse(portableBytes))
{
    Require(doc.RootElement.EnumerateObject().Select(p=>p.Name).ToHashSet().SetEquals(new[]{"format","version","entries"}),"dictionary exports only allowed document fields");
    Require(doc.RootElement.GetProperty("entries").EnumerateArray().All(e=>e.EnumerateObject().Select(p=>p.Name).ToHashSet().SetEquals(new[]{"spokenForm","spelling"})),"dictionary exports only rule fields");
}
Require(PortableDictionary.Merge(portable,merged.Entries).Added==0,"repeated imports are idempotent");
foreach(var name in new[]{"dictionary-duplicate.json","dictionary-duplicate-greek.json","dictionary-invalid-version.json","dictionary-invalid-entry.json"})
    Require(RejectsDictionary(()=>PortableDictionary.Decode(DictionaryFixture(name))),"reject invalid fixture: "+name);
Require(PortableDictionary.Key("ᾀ")==PortableDictionary.Key("ᾈ")&&PortableDictionary.Key("ᾀ")=="ᾈ"&&PortableDictionary.Key("ß")=="ß","pinned simple Unicode uppercase alias equality");
Require(RejectsDictionary(()=>PortableDictionary.Decode(new byte[PortableDictionary.MaximumBytes+1])),"reject oversized dictionary");
Require(RejectsDictionary(()=>PortableDictionary.ValidateRule("hola",new string('a',65))),"reject overlong terms");
Require(RejectsDictionary(()=>PortableDictionary.ValidateRule("hola","hola\u2028mundo")),"reject Unicode line separators");
var fullDictionary=Enumerable.Range(0,500).Select(i=>new VocabularyEntry("T"+i,"T"+i)).ToList();
Require(RejectsDictionary(()=>PortableDictionary.Merge(new[]{new VocabularyEntry("extra","extra")},fullDictionary))&&fullDictionary.Count==500,"capacity failure leaves local dictionary untouched");
Require(PortableDictionary.Merge(new[]{new VocabularyEntry("t0","replacement")},fullDictionary).Entries.SequenceEqual(fullDictionary),"capacity allows duplicate-only import");
string dictionaryFile=Path.Combine(Path.GetTempPath(),Guid.NewGuid()+".json");
try
{
    PortableDictionary.Write(dictionaryFile,merged.Entries);
    Require(PortableDictionary.Read(dictionaryFile).SequenceEqual(merged.Entries),"portable file import and export");
}
finally { File.Delete(dictionaryFile); }

string instanceFolder=Path.Combine(Path.GetTempPath(),"dikyo-instance-"+Guid.NewGuid());
try
{
    using(var owner=AppInstanceLock.TryAcquire(instanceFolder))
    {
        Require(owner is not null,"GUI history owner acquires lock");
        Require(AppInstanceLock.TryAcquire(instanceFolder) is null,"second GUI history owner rejected");
    }
    using(var next=AppInstanceLock.TryAcquire(instanceFolder))
        Require(next is not null,"GUI lock released at exit");
}
finally { if(Directory.Exists(instanceFolder)) Directory.Delete(instanceFolder,true); }

sealed class FakeOutput(float volume) : OutputDucking.IOutput
{
    private float current=volume;
    public string Id { get; set; }="test";
    public bool FailRestore { get; set; }
    public bool RoundDown { get; set; }
    public Action? BeforeWrite { get; set; }
    public float Volume { get=>current; set { if(FailRestore&&value>0.15f)throw new IOException(); BeforeWrite?.Invoke(); current=RoundDown&&value<0.15f?0.1f:value; } }
    public void Dispose() { }
}
sealed class FakeJournal : OutputDucking.IJournal
{
    public OutputDucking.Recovery? Record { get; set; }
    public bool FailNext { get; set; }
    public int? FailOnSave { get; set; }
    private int saves;
    public OutputDucking.Recovery? Load()=>Record;
    public void Save(OutputDucking.Recovery? record)
    {
        saves++;
        if(FailNext||saves==FailOnSave) { FailNext=false; throw new IOException(); }
        Record=record;
    }
    public void Dispose() { }
}
